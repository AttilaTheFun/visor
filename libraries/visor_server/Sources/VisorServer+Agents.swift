// The sessions' agents: made, bound to their records, given what the
// user says, rebuilt when a session's folder or settings change.

import ClaudeTranscript
import MessageCache
import Foundation
import VisorAgent
import VisorProtocol
import VisorSystem

extension VisorServer {
    func makeProcess(_ info: SessionInfo, resume: String?) -> AgentProcess {
        // The one harness for this agent makes and manages its process;
        // the server never branches on the agent itself. One Visor no
        // longer offers starts nothing.
        guard info.agent.startable else { return UnavailableAgentProcess(resumeID: resume) }
        let harness = harnesses.harness(for: info.agent) ?? ClaudeHarness(kind: info.agent, tool: "claude", models: [])
        // The folder may have been renamed since this conversation began.
        // Put its history where the folder looks now, so both the agent
        // and a terminal can resume it from there.
        if let resume { harness.adoptHistory(id: resume, cwd: info.cwd) }
        // A contained session's agent always auto-approves (VisorServer+Permissions).
        // No CLI of the server's own: its agent starts under agent-wrapper
        // (IdleProcess until then), and only there; a server without a
        // driver or agent-wrapper says so at the start, never falling back.
        let process = harness.makeProcess(cwd: info.cwd, skipPermissions: withPermissions(info).skipPermissions, resume: resume)
        // No model chosen is the default the session shows (this computer's
        // agent's own), said explicitly: the same agent signed in another
        // way may take another model for its default.
        process.model = info.model ?? catalog(of: harness).by(info.route).defaultModel
        process.effort = info.effort
        return process
    }

    /// Each provider's models: Claude's aliases and effort levels; Codex's
    /// from its models cache (models_cache.json in ~/.codex or $CODEX_HOME,
    /// the listed ones) with the default from its config.toml there.
    func catalogs() -> [AgentCatalog] {
        harnesses.all.map { harness in
            var catalog = catalog(of: harness)
            catalog.account = account(for: catalog.agent)
            return catalog
        }
    }

    /// A session's agent's catalog, by its route; an empty one for an
    /// agent this server doesn't know.
    func catalog(for record: SessionRecord) -> AgentCatalog {
        if record.info.agent == .antigravity {
            return AgentCatalog(agent: .antigravity, models: antigravity.models?.models ?? [], defaultModel: antigravity.models?.defaultModel)
        }
        return harnesses.harness(for: record.info.agent).map { catalog(of: $0).by(record.info.route) } ?? AgentCatalog(agent: record.info.agent, models: [])
    }

    private func catalog(of harness: any AgentHarness) -> AgentCatalog {
        var catalog = harness.catalog()
        catalog.routes = agentRoutes(harness)
        return catalog
    }

    /// Why a session of `agent` can't start by `route` here, or nil.
    func routeRefusal(_ route: AgentRoute?, for agent: AgentKind) -> String? {
        guard let route else { return nil }
        let offered = harnesses.harness(for: agent).map(agentRoutes) ?? []
        if offered.contains(where: { $0.route == route }) { return nil }
        return "\(route.title(of: agent)) can't start on this computer: it needs both \(route.rawValue) and \(agent.tool) installed."
    }

    /// Points every session that ran in `from` at `to`. The agent holds
    /// its directory from the moment it spawns, so the process is rebuilt
    /// (resumed by its own id) — at once when idle, after the turn if not.
    @discardableResult
    func relocate(from: String, to: String) -> [SessionRecord] {
        let resolvedFrom = HostFolders.resolve(from)
        let moved = sessions.filter { HostFolders.resolve($0.info.cwd) == resolvedFrom }
        for record in moved {
            record.setCWD(to)
            guard !record.info.archived else { continue }
            if record.info.busy {
                record.restartWhenIdle = true
            } else {
                rebuild(record)
            }
        }
        if !moved.isEmpty {
            saveArchive()
            broadcastSessions()
        }
        return moved
    }

    func archive(_ record: SessionRecord) {
        Self.log("session archived: \(record.info.title)")
        record.process.stop()
        if record.driven {
            containerRunner.release(session: record.info.id)
            nativeWrappers.release(session: record.info.id)
        }
        record.refreshResume()
        record.setArchived(true)
        leaveBoxes(of: record, delete: false)
        // Off the top of the list it has left (VisorServer+SessionPins).
        if record.info.pinned { setPinned(false, record) }
        record.restartWhenIdle = false
        // Archived means no process and nothing owed: it must not come back
        // running on the next launch.
        record.interrupted = false
        saveArchiveNow()
        broadcast(record.transcriptEnvelope, session: record)
        broadcastSessions()
    }

    func unarchive(_ record: SessionRecord) {
        record.setArchived(false)
        saveArchiveNow()
        broadcastSessions()
    }

    /// Carries on the turns that a restart interrupted. The agents are
    /// spawned by the send itself (resumed by their own id), so this is all
    /// it takes to bring a session back into a running state.
    func resumePending() {
        let ids = pendingResumes
        pendingResumes = []
        for id in ids {
            guard let record = session(id), !record.info.archived, record.info.agent.startable else { continue }
            let nudge = record.owedNudge ?? Self.resumeNudge
            record.nudged()
            deliver(nudge, to: record, origin: .system)
        }
        // What was waiting when the app went away goes now; behind a nudge
        // it waits for that turn to end, as any queued message does.
        // (A session held while the agent before it goes gets its queue
        // when that agent has gone: release.)
        for record in sessions where !record.info.archived && !record.info.queued.isEmpty && !record.info.busy && !record.waits {
            deliverQueued(record)
        }
        if !ids.isEmpty { broadcastSessions() }
    }

    /// Ends the agent and makes a new one on the same session, which
    /// picks the conversation up as the file stands: one built for the
    /// session as it is now (its folder, its settings). A turn in flight
    /// is cut short. The new agent starts with the next message, which is
    /// when resuming matters. With `rereading`, the transcript is read
    /// again, since the file may have moved on under another writer.
    /// A driven session's agent is never made here: it is restarted on its
    /// runner (resumeDriven), and the session stays driven.
    func rebuild(_ record: SessionRecord, rereading: Bool = false, then gone: (@MainActor () -> Void)? = nil) {
        record.restartWhenIdle = false
        if record.driven {
            resumeDriven(record, why: "restarting the agent of")
            return
        }
        let old = record.process
        record.replaceProcess(makeProcess(record.info, resume: old.resumeID))
        // The old agent goes first: until it has, what is said waits.
        record.held = true
        // It is no longer heard, so its turn is ended here.
        if record.info.busy {
            broadcast(record.apply(.activity(nil)), session: record)
            handle(.busy(false), from: record)
        }
        Task {
            await old.end(within: .seconds(3))
            if rereading { record.followFile() }
            // Not heard going: the record listens to the new one now.
            noteAgentWent(record)
            gone?()
            release(record)
        }
    }

    /// Ends the session's agent and makes a new one on the same
    /// conversation, as the user asked: stopping until the old one has
    /// gone, then starting, then running; a turn the old one was working
    /// on is carried on by a nudge that goes first.
    /// A driven session's is restarted on its runner: a resume job for its
    /// conversation, in its folder there (resumeDriven).
    func restartAgent(_ record: SessionRecord) {
        Self.log("restarting the agent of \(record.info.title) (\(record.info.id))")
        if record.driven {
            resumeDriven(record, why: "restarting the agent of")
            broadcastSessions()
            return
        }
        let working = record.info.busy
        setAgentState(record, .stopping)
        rebuild(record) { [weak self] in self?.launchAgent(record) }
        if working {
            record.enqueue(Self.restartNudge, images: [], first: true, origin: .system)
            saveArchive()
        }
        broadcastSessions()
    }

    /// Ends the session's agent and keeps it ended, as the user asked:
    /// stopping until it has gone, then stopped, through a launch of the
    /// server too, until Start Agent. A turn in flight is cut short and
    /// not carried on; what is said meanwhile waits in the queue.
    /// A driven session's runner agent is let go, and the session stays
    /// driven (stopDriven).
    func stopAgent(_ record: SessionRecord) {
        // The person's Stop: not started again with its container.
        record.heldByContainer = false
        if record.driven { return stopDriven(record) }
        Self.log("stopping the agent of \(record.info.title) (\(record.info.id))")
        setAgentState(record, .stopping)
        // Nothing is owed: a later launch resumes no turn.
        record.interrupted = false
        rebuild(record) { [weak self] in self?.setAgentState(record, .stopped) }
    }

    /// Starts the stopped agent again, as the user asked; what waited in
    /// the queue then goes over.
    /// A driven session's is started on a runner again: a resume job for
    /// its conversation (resumeDriven), never an agent here.
    func startAgent(_ record: SessionRecord) {
        Self.log("starting the agent of \(record.info.title) (\(record.info.id))")
        if record.driven {
            // Stopped with its container, or as its agents kept ending: told
            // what that cut off. After a person's Stop nothing is owed.
            let held = record.heldByContainer
            if startNextDriven(record, why: "starting the agent of") { tellWhatItIsOwed(record, containerStopped: held) }
            return
        }
        launchAgent(record)
        release(record)
    }

    /// The agent's process started now rather than by the next message:
    /// starting, then running once it is up. One that cannot start (its
    /// tool is not found) is stopped, and the session says why.
    func launchAgent(_ record: SessionRecord) {
        // Put away meanwhile (archived while it was stopping): no agent.
        // Under agent-wrapper, when native agents dial in
        // (VisorServer+NativeDialIn). Nor for a driven session otherwise:
        // its agent is its runner's to start.
        guard !record.info.archived else { return }
        if startsNativeAgent(record) { return }
        guard !record.driven else { return }
        setAgentState(record, .starting)
        if !record.isBound { bind(record) }
        do {
            try record.process.start()
            // Kept with its pid, which finds this agent again if we are
            // killed outright.
            setAgentState(record, .running)
        } catch {
            broadcast(record.apply(.failure(error.localizedDescription)), session: record)
            setAgentState(record, .stopped)
            if case AgentProcessError.toolMissing(let tool) = error { Task { await ToolPath.locate([tool]) } }
        }
    }

    /// Where the session's agent is now: kept with the session and told
    /// to every client.
    func setAgentState(_ record: SessionRecord, _ state: AgentState) {
        guard record.info.agentState != state else { return }
        record.info.agentState = state
        // A stopped agent's subagents stopped with it.
        if state == .stopped, record.info.subagents.contains(where: \.running) { refreshSubagents(of: record) }
        saveArchive()
        broadcastSessions()
    }

    /// A driven session's agent gone, or let go for the next one: its state
    /// is `state` (starting, stopped) before its turn is ended, never
    /// after. A turn's end hands over what waits, and to a session still
    /// said to be running that started an agent for it, beside the one its
    /// caller was about to start: two on one conversation. What it was
    /// handed and never wrote down is no longer on its way (noteAgentWent):
    /// it showed under every later turn otherwise.
    func endTurn(_ record: SessionRecord, as state: AgentState) {
        noteAgentWent(record)
        // The next agent is made as the session is now.
        record.restartWhenIdle = false
        setAgentState(record, state)
        guard record.info.busy else { return }
        broadcast(record.apply(.activity(nil)), session: record)
        handle(.busy(false), from: record)
    }

    /// The conversation carries on from the newest branch, at the user's
    /// word, rather than the one the session kept to: the chat is read
    /// again from it, and the agent (which holds the old branch while it
    /// runs) is made again, so the next message resumes where Claude Code
    /// would — on that branch. A turn in flight is cut short.
    func continueOtherBranch(_ record: SessionRecord) {
        Self.log("continuing the newest branch of \(record.info.title) (\(record.info.id))")
        record.head = nil
        record.leaf = nil
        record.otherBranch = nil
        record.branchKept = false
        record.info.otherBranch = nil
        record.switchingBranch = true
        // The cache kept no rows for a branch it was not on: the file is
        // read again from its start.
        do { try ServerCache.shared.resetSource(record.info.id, state: SourceState(path: "", identity: "", bytes: 0, nextSeq: 0)) } catch {
            Self.log("index: reset \(record.info.id): \(String(describing: error))")
        }
        rebuild(record, rereading: true)
        saveArchive()
        broadcastSessions()
    }

    /// The agent before this one is gone: what waited for that goes over.
    func release(_ record: SessionRecord) {
        record.held = false
        guard !record.info.archived, !record.info.busy, !record.info.queued.isEmpty else { return }
        deliverQueued(record)
    }

    /// What waits goes over as the next turn: the messages in front joined
    /// into one, oldest first (SessionRecord.takeQueuedTurn), so the agent
    /// answers them together; a slash command on its own, and what follows
    /// it when the agent is idle again. A turn is never stopped to reach the
    /// next: a stop is Claude Code's Esc, which ends every tool still
    /// running, background subagents' too (a session lost five subagents
    /// to a second message waiting); stopping is the person's (Stop, Send
    /// Now), never the cost of a queue. A message that starts no turn
    /// (Codex's /goal) is followed at once by the next.
    ///
    /// Only to a session that can take a message now: one that is working,
    /// or held while the agent before it goes, keeps its queue (deliver
    /// would only put the message back, and going round again was a loop
    /// that froze the Mac). A loop, not recursion, and it stops the moment
    /// a message was not taken.
    func deliverQueued(_ record: SessionRecord) {
        guard !record.waits, !record.info.busy, !record.info.archived, !record.info.queued.isEmpty, !waitsForRestart(record),
              !waitsForSignIn(record) else { return }
        while !record.waits, !record.info.busy, !record.info.archived {
            let mail = record.queuedMail
            guard let next = record.takeQueuedTurn() else { return }
            let waiting = record.info.queued.count
            broadcastSessions()
            deliver(next.text, to: record, images: next.images, origin: next.origin)
            // Put back rather than taken: nothing more now.
            if record.info.queued.count > waiting { return }
            // The mail in it is its agent's now.
            let left = record.queuedMail
            markRead(mail.filter { !left.contains($0) }, in: record)
            guard !record.info.queued.isEmpty else { return }
        }
    }

    /// `paths` as the session's agent can read them: as they are, or, for a
    /// session in a container (which sees only the folders it shares),
    /// copies in its Sessions folder under `.visor/images/`, kept by the
    /// picture's own folder and name (the same picture is one copy), named
    /// by the guest's path. Its row's picture is the copy, which this
    /// computer reads at the host's path of it (containerPathOnHost). A path
    /// not copied stays as it was.
    func readable(_ paths: [String], by record: SessionRecord) -> [String] {
        guard let placed = container(of: record), let box = engine(for: placed), let sessions = box.sessionsShare else { return paths }
        let shared = URL(fileURLWithPath: sessions.host, isDirectory: true).appendingPathComponent(".visor/images", isDirectory: true)
        return paths.map { path in
            let expanded = (path as NSString).expandingTildeInPath
            // Already where it can see it.
            if let inGuest = box.shares.guest(forHost: expanded) { return inGuest }
            let source = URL(fileURLWithPath: expanded)
            let copy = shared.appendingPathComponent(source.deletingLastPathComponent().lastPathComponent, isDirectory: true)
                .appendingPathComponent(source.lastPathComponent)
            if !FileManager.default.fileExists(atPath: copy.path) {
                do {
                    try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: source, to: copy)
                } catch {
                    Self.log("\(record.info.title) (\(record.info.id)): \(path) couldn't be put where its agent can read it: \(error)")
                    return path
                }
            }
            return sessions.guest(forHost: copy.path) ?? copy.path
        }
    }

    /// Words for the session's agent, from `origin`: the person (a
    /// client's `send`), another session (mail, or the notice of it) or
    /// the server itself. The turn they start is that origin's
    /// (`info.turnOrigin`), which decides whether its end is told
    /// (VisorServer+Push, a client's own notifications); waiting in the
    /// queue, they keep it.
    func deliver(_ text: String, to record: SessionRecord, images: [String] = [], origin: TurnOrigin = .user) {
        // `/btw`, `/fork` and `/branch` are Visor's: a side question goes
        // at once, working or not, and a fork or branch is a new session.
        if images.isEmpty, performSubSessionCommand(text, on: record) { return }
        // `/login` signs Claude Code or Codex in again, beside the agent: no
        // turn, and nothing for the agent, working or not.
        if record.info.route != nil || Self.signInCommand(for: record.info.agent) != nil, images.isEmpty,
           let arguments = Self.signInArguments(text) {
            startSignIn(record, arguments: arguments)
            broadcast(record.ephemeralEnvelope, session: record)
            return
        }
        // A turn in flight is left alone. What the user says now waits its
        // turn and goes over as soon as the agent falls idle — interrupting
        // is a deliberate act (`stop`), not the cost of typing.
        // Nor is anything said while the agent before this one is going.
        if record.info.busy || record.waits {
            // Clearing the goal is stopping it: it goes ahead of anything
            // waiting, and the turn working toward the goal is stopped now
            // rather than run to its end.
            let clearsGoal = SessionRecord.clearsGoal(text)
            record.enqueue(text, images: images, first: clearsGoal, origin: origin)
            saveArchive()
            broadcastSessions()
            if clearsGoal, record.info.busy, !record.waits { record.process.interrupt() }
            return
        }
        // Its container restarts once none of its sessions works.
        if waitsForRestart(record) {
            record.enqueue(text, images: images, origin: origin)
            saveArchive()
            broadcastSessions()
            return
        }
        // No turn that could only fail: its container isn't signed in. Just
        // signed in, with words still waiting for that: behind them.
        let behind = record.heldForSignIn && !record.info.queued.isEmpty
        if waitsForSignIn(record) || behind {
            record.heldForSignIn = true
            record.enqueue(text, images: images, origin: origin)
            saveArchive()
            broadcastSessions()
            return
        }
        // The agent this message starts, under agent-wrapper when native
        // agents dial in (VisorServer+NativeDialIn): what follows goes to
        // its process, which holds it until the wrapper dials.
        _ = startsNativeAgent(record)
        let text = withWordOfDisk(text, for: record)
        record.appendUser(text, images: images, origin: origin)
        // A command the agent's process takes itself is no turn of its own:
        // the session works only once the agent says a turn began. A Codex
        // command to a driven Codex (its wrapper runs it: `/goal`, say) is
        // one too, and no log of Codex's writes it, so its row (and a
        // goal's card) is written here.
        let codexCommand = record.driven && record.info.agent == .codex && images.isEmpty && CodexCommand(text) != nil
        let turn = !codexCommand && record.process.startsTurn(text)
        if codexCommand {
            let id = "command-" + UUID().uuidString.lowercased()
            var rows = [TranscriptEntry(id: id, role: .user, text: text.trimmingCharacters(in: .whitespacesAndNewlines))]
            if let card = TranscriptEntry.goalCard(for: text, after: id) { rows.append(card) }
            handle(.rows(rows), from: record)
        }
        if turn { record.info.turnOrigin = origin }
        // Written down before the turn runs: if the app is killed while the
        // agent is working, the message the user sent is still here when it
        // comes back (the store is otherwise written at the end of a turn),
        // and `interrupted` says a reply is still owed.
        if turn { record.interrupted = true }
        saveArchive()
        // The adapter's events reach subscribers through the record; bound
        // once, the first time the session takes a turn.
        if !record.isBound { bind(record) }
        var forAgent = text
        if !images.isEmpty {
            // Where its agent can read them: a session in the Sessions
            // container sees this computer's files only on the volumes it
            // shares, so its pictures are copied there first.
            let list = readable(images, by: record).map { "- " + $0 }.joined(separator: "\n")
            // Pictures by that name; with a video among them, files — the
            // agent reads a video by the tools it has, not as a picture.
            let pictures = images.allSatisfy { AgentImages.pixelSize(path: $0) != nil }
            let heading = pictures ? (images.count == 1 ? "Attached image:" : "Attached images:")
                                   : (images.count == 1 ? "Attached file:" : "Attached files:")
            forAgent = (text.isEmpty ? "" : text + "\n\n") + heading + "\n" + list
        }
        // A conversation carried on elsewhere is picked up on this branch.
        record.process.resume(at: record.wentOnElsewhere ? record.leaf : nil)
        // On its way until the agent says its turn has begun.
        if turn { record.sending = true }
        record.handedOver = .now
        record.noteHanded(forAgent, text: text, images: images, origin: origin)
        do {
            try record.process.send(forAgent)
            // The spawn happened inside `send`, so the pid is knowable
            // only now — and it is what finds this agent again if we are
            // killed outright.
            saveArchiveNow()
            // Working from now, not from when the agent says so: what the
            // user sends next (a command after its words, split by the
            // client) waits for this turn rather than landing inside it.
            if turn, !record.info.busy { broadcast(record.apply(.busy(true)), session: record) }
        } catch {
            // Said where the person sees it, and in the log: the message is
            // on the record, and its agent never had it.
            Self.log("a message to \(record.info.title) (\(record.info.id)) could not be handed to its agent: \(error.localizedDescription)")
            broadcast(record.apply(.failure(error.localizedDescription)), session: record)
            broadcast(record.apply(.busy(false)), session: record)
            // Not where the tools usually are: the login shell is asked,
            // so the next try knows.
            if case AgentProcessError.toolMissing(let tool) = error { Task { await ToolPath.locate([tool]) } }
        }
    }

    func bind(_ record: SessionRecord) {
        record.onFileRows = { [weak self, weak record] rows in
            guard let self, let record else { return }
            for row in rows { self.broadcast(.entry(session: record.info.id, row), session: record) }
            self.sendMarkedMessages(in: rows, of: record)
        }
        record.onFileReplaced = { [weak self, weak record] in
            guard let self, let record else { return }
            self.broadcast(record.transcriptEnvelope, session: record)
            self.saveArchive()
        }
        record.onInfoChanged = { [weak self] in self?.broadcastSessionsSoon() }
        givePagingLog(to: record)
        record.listen { [weak self, weak record] event in
            guard let self, let record else { return }
            self.handle(event, from: record)
        }
    }

    /// One thing an agent did: applied to its session's record, and told
    /// to whoever watches it.
    func handle(_ event: AgentEvent, from record: SessionRecord) {
        let (reported, asked) = (record.info.reportedModel, record.info.modelAsked)
        // A turn the agent began itself, nothing having been handed to it
        // (a goal's next step, a loop waking): the server's, not the
        // person's — and not the mail's it may follow.
        if case .busy(true) = event, !record.info.busy { record.info.turnOrigin = .system }
        // Streamed words say only that the agent is responding: told
        // once, when the turn's state moves to it (VisorServer+Turn); the
        // pieces after the first do nothing at all.
        if case .delta = event {
            guard !record.responding else { return }
            _ = record.apply(event)
            tellTurn(record)
            return
        }
        // Visor's own tools (its messages, notify, wake_me) are never held
        // for approval: a session that asks before acting can still reach
        // the person and the other sessions, even with nobody to answer.
        if case .question(let request) = event, request.questions == nil, Self.isVisorOwnTool(request.tool),
           record.process.decide(request.id, allow: true, answers: nil) {
            Self.log("\(record.info.title): \(request.tool) allowed without asking (Visor's own tool)")
            return
        }
        // Nothing to say is nothing sent.
        broadcast(record.apply(event), session: record)
        if case .model(let model) = event, catalog(for: record).isChosen(record.info.model, running: model) == true { record.modelTaken() }
        if case .background = event { moveWrapperOnceHeard(record) }
        tellTurn(record)
        noteSubagents(after: event, of: record)
        // Nil once the agent has gone.
        if case .memory(nil) = event { noteAgentWent(record) }
        switch event {
        case .context, .compacted, .session, .background, .goal, .question, .withdrawn, .manual:
            // These land in the session list, not an envelope (a question
            // as the session's waiting, besides its own envelope).
            broadcastSessions()
        case .spent, .memory:
            broadcastSessionsSoon()
        case .plan(let plan, let subscription):
            // By a route another pays: nothing of the agent's own account.
            if record.info.route == nil { keepPlan(plan, subscription: subscription, for: record.info.agent) }
        case .limits(let limits):
            if record.info.route == nil { keepLimits(limits, for: record.info.agent) }
        case .model:
            if record.info.reportedModel != reported || record.info.modelAsked != asked { broadcastSessions() }
        case .modelRefused(let model, let reason):
            Self.log("\(record.info.title): its agent didn't take the model \(model): \(reason)")
            broadcastSessions()
        case .failure(let words):
            holdSignedOut(record, saying: words)
        case .neverBegun(let messages):
            let count = record.putBack(messages)
            Self.log("\(record.info.title) (\(record.info.id)): its agent ended before it began \(count) message(s): they wait for the next")
            saveArchive()
            broadcastSessions()
        case .commands(let list):
            keepCommands(list, for: record.info.agent)
        case .busy(let busy):
            // The turn's status lines, whole, whenever they change.
            if !busy { broadcast(.status(session: record.info.id, items: []), session: record) }
            // The agent's own id appears with the first turn; the
            // transcript is written down whenever a turn ends.
            record.refreshResume()
            // A turn the agent began itself is owed as one sent is.
            if busy { record.interrupted = true }
            // Stopped with its container, its connection's end may be heard
            // only now: what it is owed stands.
            if !busy, !record.heldByContainer { record.interrupted = false }
            if !busy { saveArchive() }
            if !busy { letGoOfTaken(record) }
            // What the agent wrote to other sessions this turn, sent.
            if !busy { sendMarkedMessages(of: record) }
            broadcastSessions()
            // An archived session takes no turns, and one whose last
            // agent is still going waits for it.
            guard !busy, !record.info.archived, !record.waits else { return }
            if record.restartWhenIdle {
                // Rebuilt rather than merely stopped: a flag the agent
                // takes at launch (its permission mode, its model)
                // survives a restart of the same object, but its
                // directory does not — that is fixed when the process is
                // made. What waited goes over once the old agent is gone.
                rebuild(record)
            } else if moveOntoContainerAccountAtTurnEnd(record) {
                // Its agent starts again on the Claude account its
                // container is signed in to now; what waited goes to it.
            } else if moveOntoProgram(record) {
                // Its agent starts again on the version in use there now.
            } else if !record.info.queued.isEmpty {
                // What was said during the turn goes over in the order it
                // was said, a message at a time (deliverQueued).
                deliverQueued(record)
            } else if wrapperMovesWaiting[record.info.id] != nil {
                // Its turn over and nothing waiting: its agent moves onto
                // the shipped agent-wrapper now (VisorServer+WrapperUpdate).
                moveWrapperIfIdle(record)
            }
        default:
            break
        }
    }

    package func session(_ id: String?) -> SessionRecord? {
        guard let id else { return nil }
        // Its id as given, else in another case: the dispatcher keys a
        // session in lower case (JobQueue.key), so a runner's agent names
        // one REST made (Foundation's upper-case UUID) so; found as is, it
        // was another session (pilot 3, 18 Nov: moved, it was two).
        return sessions.first { $0.info.id == id } ?? sessions.first { $0.info.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// Visor's own MCP tools, which a session's agent may use without
    /// asking: talking to the other sessions and the person, and being
    /// woken. Not the admin container's moves, nor any server Visor passes
    /// on (`mcp__visor__<server>__<tool>`).
    nonisolated static let visorOwnTools: Set<String> = ["list_sessions", "send_message", "read_messages", "message_status",
                                                         "read_inbox", "read_outbox", "notify", "wake_me", "wake_ups", "release_admin", "take_file"]

    /// Whether `tool`, as the agent names it, is one of Visor's own:
    /// `mcp__visor__<name>` (Claude's), or the name alone.
    nonisolated static func isVisorOwnTool(_ tool: String) -> Bool {
        let name = tool.hasPrefix("mcp__visor__") ? String(tool.dropFirst("mcp__visor__".count)) : tool
        return visorOwnTools.contains(name)
    }
}

// Sessions placed in this Mac's Sessions container (docs/containers.md,
// "Placing sessions"): a session is on this Mac or in its container, and
// moves between the two (Move to Container, Move Back). In the container,
// Visor starts the session's agent itself (agent_protocol's agent-wrapper,
// exec'd by the engine: SessionsContainer.startAgent) with a token of its
// own, and drives it as any driven session (DrivenProcess: its rows, mail,
// approvals, interrupts; the hand-back when it moves back). Nothing claims
// it: the dispatcher's queue isn't used.
//
// - Move to Container ends the agent here, and starts one in the container
//   on the same conversation (the driver's Conversation sends it down). A
//   session working under a folder the container shares (Sessions, the
//   checkouts' folder) keeps it; any other works in a folder of its own,
//   `<Sessions>/Claude/<id>`, with nothing cloned into it (Logan, 26 Nov
//   2026): its agent clones what it needs into the checkouts' folder
//   itself. Its prompts are skipped (the container is its sandbox). One
//   whose agent can't start there is moved straight back.
// - Its agent's end, unless it was let go (Stop Agent, Restart Agent, Move
//   Back, archived or ended), starts another on its latest conversation:
//   the container restarted under it (an update of its image, a crash), or
//   its wrapper ended. Three quick ends in a row stop it instead, as does a
//   container held stopped (Stop, or turned off), each saying why.
// - A server's start (its update, a crash) takes the container down with
//   it: its sessions' agents are started again once the engine is given,
//   each on its latest conversation, a turn that was under way picked up
//   by a nudge, as a host session's is.

import Foundation
import VisorAgent
import VisorProtocol

extension VisorServer {
    /// Whether `record` is placed in one of this computer's containers.
    func isInContainer(_ record: SessionRecord) -> Bool { container(of: record) != nil }

    /// Which container `record` is placed in (its move's runner, as this
    /// server set it), if any.
    package func container(of record: SessionRecord) -> PlacedContainer? {
        guard record.driven, let runsOn = record.move?.runsOn else { return nil }
        return PlacedContainer(rawValue: runsOn)
    }

    /// The engine of `container`, as the binary gave it; nil without one.
    /// The host's path of a path in either container's shared folders (the
    /// Sessions container's, then the admin container's); `path` itself
    /// when it's in neither, or they share it at the same path.
    func containerPathOnHost(_ path: String) -> String {
        ([sessionsContainer, adminContainer].compactMap { $0?.shares }.flatMap { $0 }).host(forGuest: path) ?? path
    }

    func engine(for container: PlacedContainer) -> (any SessionsContainer)? {
        container == .sessions ? sessionsContainer : adminContainer
    }

    /// The sessions placed in the Sessions container whose agents should
    /// run: what keeps it from its idle stop, and starts it with the server.
    public var placedInContainer: Int { placed(in: .sessions) }

    /// The same of the admin container.
    public var placedInAdminContainer: Int { placed(in: .admin) }

    /// The sessions placed in `container` whose agents should run.
    package func placed(in container: PlacedContainer) -> Int {
        sessions.filter { self.container(of: $0) == container && !$0.info.archived && $0.info.agentState != .stopped }.count
    }

    /// Move to Container: the session's agent here ended, and one started
    /// in the Sessions container on the same conversation. Refused for a
    /// session that isn't here, isn't Claude Code's, is archived or
    /// mid-turn, has no conversation yet, or whose own folder is in a
    /// repository outside the container's folders with work not yet pushed
    /// (left here, out of its agent's reach there); and while the container
    /// can't take sessions (off, no egress). Answered once its agent has
    /// started there (or the session is back, saying why not).
    /// `into`: the Sessions container, unless the admin container is asked
    /// for: only moveIntoAdmin does, with a placement kept first.
    package func moveToContainer(_ id: String, into target: PlacedContainer = .sessions) async -> Result<Void, AgentJobRefusal> {
        guard let container = engine(for: target), drivenProcess != nil else {
            return .failure(AgentJobRefusal(target == .sessions ? Self.noContainerEngine : Self.noAdminContainerEngine))
        }
        guard let record = session(id) else { return .failure(AgentJobRefusal("No such session.")) }
        if target == .admin, !mayRunInAdmin(id) {
            return .failure(AgentJobRefusal("“\(record.info.title)” has no admin placement: it can't move into the admin container."))
        }
        // Its agent under agent-wrapper here goes first: it moves from the
        // host path, as a host's agent does.
        if isDialIn(record) { await leaveDialInWhenEnded(record) }
        if let refusal = containerMoveRefusal(record) { return .failure(refusal) }
        if let route = record.info.route, let refusal = await containerRouteRefusal(route, record.info.agent, in: target) { return .failure(refusal) }
        if target == .admin, record.info.agent != .claude {
            return .failure(AgentJobRefusal("The admin container carries on Claude Code sessions alone."))
        }
        let status = await container.status()
        guard status.takesSessions else { return .failure(AgentJobRefusal(Self.containerRefusal(status, target))) }
        guard let resume = record.process.resumeID, !resume.isEmpty else {
            return .failure(AgentJobRefusal("“\(record.info.title)” has no conversation to carry on yet."))
        }
        let shared = container.sharedFolders
        let cwd = (record.info.cwd as NSString).expandingTildeInPath
        guard let sessions = shared.first else { return .failure(AgentJobRefusal(Self.noSessionsShared)) }
        // This computer's folder as the container sees it, when it shares it
        // (at another path once there's one volume: /Volumes/Visor/Sources/x
        // is /Volumes/Sources/x there).
        let inGuest = container.shares.guest(forHost: cwd)
        // What the container shares is there as it is. Nothing else goes
        // with it: no repository is cloned for it (once, the repositories its
        // conversation named under this home folder were, and Overcast, moved
        // from another Mac, was given isomer, a checkout of this Mac's its
        // transcript named). Its own folder's repository stays here, so work
        // in it that isn't pushed would be out of its agent's reach.
        let keeps = inGuest != nil
        if !keeps, let own = await ProjectSurvey.repository(at: cwd), own.unshared {
            return .failure(AgentJobRefusal("\(own.path) has work that isn't pushed: push it first, so its agent in \(target.named) "
                + "can clone it."))
        }
        // Looked at again: git took a while.
        if let refusal = containerMoveRefusal(record) { return .failure(refusal) }
        let agent = UUID().uuidString.lowercased()
        let folder = inGuest ?? SessionFolders(sessions: sessions).folder(agent: record.info.agent, id: record.info.id)
        // Codex's thread goes in with it: copied into the container's Codex
        // folder, while its agent here is idle, before anything is ended.
        if record.info.agent == .codex {
            guard let from = Self.hostCodexFolder, let to = containerCodexFolderOnHost(container) else {
                return .failure(AgentJobRefusal(Self.noSessionsShared))
            }
            makeContainerCodexFolder(in: container, sessions: sessions)
            do {
                try Self.carryCodexThread(resume, from: from, to: to)
            } catch {
                return .failure(AgentJobRefusal("Its Codex thread couldn't go with it: \((error as? LocalizedError)?.errorDescription ?? "\(error)")"))
            }
        }
        var move = AgentJobMove(agent: agent, session: record.info.id, title: record.info.title, model: record.info.model ?? "",
                                effort: record.info.effort ?? "", resume: resume, cwd: cwd,
                                runsOn: target.rawValue, workingDirectory: folder, skipPermissions: true)
        // The agent here goes first.
        await record.process.end(within: .seconds(5))
        if let drivenProcess { record.replaceProcess(drivenProcess(record.info)) }
        record.driven = true
        // The container is its sandbox: its prompts are skipped there, as a
        // container runner's always were (#391), and back here it has its
        // own setting again (skippedHere).
        move.skippedHere = record.info.skipPermissions
        record.setPermissions(skip: true)
        record.move = move
        record.notice = keeps ? nil : Self.dated(Self.newFolderNotice(folder, leaving: cwd, checkouts: shared.dropFirst().first, in: target))
        record.runsInContainer = true
        setAgentState(record, .starting)
        Self.log("moving \(record.info.title) (\(record.info.id)) into \(target.named), carrying on \(resume) in \(folder)"
            + (keeps ? "" : ", a folder of its own, nothing cloned"))
        saveArchiveNow()
        broadcastSessions()
        return await startInContainer(record, first: true)
    }

    /// New Session in the Sessions container: a Claude Code or Codex
    /// session whose agent starts there, in a folder of its own on Sessions
    /// (`<Sessions>/Claude/<id>` or `<Sessions>/Codex/<id>`, as this
    /// computer's sessions have), with
    /// `prompt` its first message if one is given. Its id, once its agent
    /// has started there; refused while the container can't take
    /// sessions, and, if its agent can't start, the session is removed.
    package func startSessionInContainer(agent: AgentKind = .claude, by route: AgentRoute? = nil, title: String = "", model: String? = nil, effort: String? = nil,
                                         prompt: String? = nil) async -> Result<String, AgentJobRefusal> {
        guard agent.startable else { return .failure(AgentJobRefusal("The Sessions container can't run \(agent.title).")) }
        guard let container = sessionsContainer, let drivenProcess else { return .failure(AgentJobRefusal(Self.noContainerEngine)) }
        let status = await container.status()
        guard status.takesSessions else { return .failure(AgentJobRefusal(Self.containerRefusal(status))) }
        guard let volume = container.sharedFolders.first else { return .failure(AgentJobRefusal(Self.noSessionsShared)) }
        if let route, let refusal = await containerRouteRefusal(route, agent, in: .sessions) { return .failure(refusal) }
        if agent == .antigravity, let refusal = await antigravityRefusal(in: .sessions) { return .failure(refusal) }
        let id = UUID().uuidString.lowercased()
        let folder = SessionFolders(sessions: volume).folder(agent: agent, id: id)
        let named = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var info = SessionInfo(id: id, agent: agent, cwd: folder, title: named.isEmpty ? "\(route?.title(of: agent) ?? agent.title) (container)" : String(named.prefix(60)),
                               skipPermissions: true, model: model, effort: effort, created: Date().timeIntervalSince1970)
        info.route = route
        info.agentState = .starting
        let record = SessionRecord(info: info, process: drivenProcess(info))
        record.driven = true
        record.runsInContainer = true
        record.move = AgentJobMove(agent: UUID().uuidString.lowercased(), session: id, title: info.title, model: model ?? "", effort: effort ?? "",
                                   resume: "", cwd: folder, runsOn: ContainerRunner.runsOn, workingDirectory: folder, skipPermissions: true)
        if let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { record.enqueue(prompt) }
        sessions.append(record)
        Self.log("session started in the Sessions container: \(info.title) (\(id)) in \(folder)")
        saveArchiveNow()
        broadcastSessions()
        if case .failure(let refusal) = await startInContainer(record, first: false) {
            sessions.removeAll { $0 === record }
            saveArchiveNow()
            broadcastSessions()
            return .failure(refusal)
        }
        return .success(id)
    }

    /// `POST /api/container/sessions {agent, route, title, model, effort, text}`: a new
    /// session in the container, once its agent has started there.
    func restStartSessionInContainer(_ call: RESTCall) async -> HTTPResponse {
        let body = call.body
        switch await startSessionInContainer(agent: body.agent ?? .claude, by: body.route, title: body.title ?? "", model: body.model, effort: body.effort,
                                             prompt: body.text) {
        case .success(let id):
            return .json(Envelope.sessions(session(id).map { [$0.info] } ?? []).encoded())
        case .failure(let refusal):
            return HTTPResponse(400, Envelope.error(refusal.reason).encoded())
        }
    }

    /// Why `record` can't move into the container now, if it can't.
    private func containerMoveRefusal(_ record: SessionRecord) -> AgentJobRefusal? {
        let title = record.info.title
        if let placed = container(of: record) { return AgentJobRefusal("“\(title)” is in \(placed.named) already.") }
        if record.driven { return AgentJobRefusal("“\(title)” runs on a runner: move it back to this computer first.") }
        if !Self.containerAgents.contains(record.info.agent) {
            return AgentJobRefusal("The Sessions container carries on Claude Code and Codex sessions, not \(record.info.agent.title).")
        }
        if record.info.archived { return AgentJobRefusal("“\(title)” is archived: unarchive it first.") }
        if record.info.busy { return AgentJobRefusal("“\(title)” is working: move it once its turn has ended.") }
        if isHandingBack(record.info.id) { return AgentJobRefusal("“\(title)” is moving back already.") }
        return nil
    }

    /// What a session moved into the container from a folder it doesn't
    /// share is told: where it works there, that nothing came with it, and
    /// where its agent clones what it needs (`checkouts`, when shared).
    static func newFolderNotice(_ folder: String, leaving cwd: String, checkouts: String?, in container: PlacedContainer = .sessions) -> String {
        "In \(container.named), in a folder of its own, \(folder): nothing was cloned into it, and \(cwd) stays on this computer. "
            + "Its agent clones what it needs" + (checkouts.map { " into \($0)" } ?? "") + "."
    }

    /// What a session is told when the container shares no Sessions volume
    /// (its engine names it, from volumes.json: never a path assumed here).
    static let noSessionsShared = "The Sessions container shares no Sessions volume: make it with Visor Disk Utility."

    /// What a session is told when the container can't take it.
    static func containerRefusal(_ status: ContainerStatus, _ container: PlacedContainer = .sessions) -> String {
        if !status.canRun { return "This Mac can't run \(container.named): " + (status.errors.last ?? "it needs macOS 26 or later on Apple silicon.") }
        if !status.enabled {
            return "\(container.Named) is off: turn it on in Settings › " + (container == .sessions ? "Sessions Container." : "Admin Container.")
        }
        if status.state == .noEgress { return "\(container.Named) has no egress (\(status.egress ?? "its check failed")): Check Again in Settings." }
        return "\(container.Named) can't take sessions now (\(status.state.rawValue))."
    }

    /// `record`'s move's agent started in the container: known to the
    /// runner first (its wrapper may dial in at once), with its own token,
    /// on its latest conversation, in the folder it works in there, and
    /// watched to its end. One that can't start, on its first move in,
    /// brings its session straight back; later, it's tried again a few
    /// times (`retrying`), then stops and says why.
    @discardableResult
    func startInContainer(_ record: SessionRecord, first: Bool, retrying: Bool = false) async -> Result<Void, AgentJobRefusal> {
        guard let move = record.move, !move.agent.isEmpty, let placed = container(of: record) else {
            return .failure(AgentJobRefusal("“\(record.info.title)” isn't placed in a container."))
        }
        // Not known while it starts: nothing starts it again meanwhile.
        record.startedOnAccount = nil
        record.startedWithEntries = nil
        // Who it commits as, asked of agent-proxy first (found once, then
        // kept): the guards below see the session as it is once answered.
        var git = await containerGitIdentityForStart(in: placed)
        // As the owner, with the address set for their commits, if one is.
        if placed == .admin, let found = git, let email = settings.adminContainer?.gitEmail {
            git = ContainerGitIdentity(name: found.name, email: email)
        }
        // The container's own Claude sign-in, asked first where it isn't
        // known yet (never of the admin container for a session that may not
        // run there: asking starts it).
        var signedIn = false
        if record.info.agent == .claude, record.info.route == nil, placed == .sessions || mayRunInAdmin(record.info.id) {
            signedIn = await containerSignedInForStart(in: placed)
        }
        guard record.move?.agent == move.agent, container(of: record) == placed else {
            return .failure(AgentJobRefusal("“\(record.info.title)” isn't placed in \(placed.named)."))
        }
        let id = record.info.id
        let agent = ContainerRunner.key(move.agent)
        // Never an agent in the admin container without a placement that
        // hasn't ended, whatever placed it there.
        if placed == .admin, !mayRunInAdmin(id) {
            Self.log("admin: no agent started in the admin container for \(record.info.title) (\(id)): it has no admin placement")
            return .failure(AgentJobRefusal("“\(record.info.title)” has no admin placement: it can't run in the admin container."))
        }
        guard let box = engine(for: placed) else {
            containerRunner.waiting.insert(id)
            return .failure(AgentJobRefusal(placed == .sessions ? Self.noContainerEngine : Self.noAdminContainerEngine))
        }
        guard let sessions = box.sharedFolders.first else { return .failure(AgentJobRefusal(Self.noSessionsShared)) }
        if record.info.agent == .codex { makeContainerCodexFolder(in: box, sessions: sessions) }
        containerRunner.place(agent, session: id, resume: move.resume, cwd: move.cwd, in: placed)
        let route = record.info.route
        let harness = route?.harness(of: record.info.agent) ?? Self.containerHarness(for: record.info.agent, runner: containerRunner.harness)
        var request = ContainerAgent(
            agent: agent, session: id, title: move.title, harness: harness == "claude" ? nil : harness,
            model: move.model.isEmpty ? nil : move.model, effort: move.effort.isEmpty ? nil : move.effort,
            workingDirectory: move.workingDirectory, resumeSessionID: move.resumeOnRunner, skipPermissions: move.skipPermissions,
            token: containerRunner.token(for: agent),
            // The container's Claude folder is on Sessions, so what its
            // agents say survives the container, and the host can read it;
            // its credential is its own sign-in there; it commits as the
            // GitHub App's bot, where agent-proxy has one.
            environment: Self.containerAgentEnvironment(record.info.agent, sessions: sessions, git: git, by: route)
                .merging(placed == .admin ? Self.adminGitEnvironment : [:]) { _, admin in admin })
        request.memoryLimit = sessionMemoryBytes(in: placed)
        // Codex's MCP from agent-proxy's pass-through (Nimbus's), which it
        // can't read from Claude's `.claude.json`: each server by its URL
        // there, its token the agent's own for the pass-through, in its
        // environment (VisorServer+ContainerCodex).
        if record.info.agent == .codex, placed == .sessions, let token = containerRunner.passThroughToken(for: agent) {
            let servers = Self.containerCodexMCPServers(settings.agentProxy)
            if !servers.isEmpty {
                request.mcpServers = servers
                request.environment[Self.containerMCPTokenVariable] = token
            }
        }
        // The Claude account it starts on, if the container has its own:
        // another one signed in to later has it started again
        // (VisorServer+ContainerAccountChange).
        if record.info.agent == .claude, route == nil {
            record.startedOnAccount = (signedIn ? containerClaudeAccount(in: placed) : nil) ?? Self.noAccountOfItsOwn
        } else if record.info.agent == .codex, route == nil, placed == .sessions {
            record.startedOnAccount = containerCodexAccount() ?? Self.noAccountOfItsOwn
        }
        record.startedWithEntries = entriesTold(record.info.agent, in: placed)
        do {
            // Never started as the plain agent instead, on another account.
            if let route, let refusal = await containerRouteRefusal(route, record.info.agent, in: placed) { throw refusal }
            if record.info.agent == .antigravity, let refusal = await antigravityRefusal(in: placed) { throw refusal }
            let run = try await box.startAgent(request)
            containerRunner.started(agent, run: run)
            if placed == .sessions { askModelsAgain() }
            containerRunner.failedStarts[id] = nil
            Self.log("container: \(agent) started in \(placed.rawValue) for \(record.info.title) (\(id)), carrying on \(move.resumeOnRunner) in \(move.workingDirectory)")
            Task { [weak self] in
                let status = await run.wait()
                await self?.containerAgentEnded(agent, status: status)
            }
            // What its agent runs, as the container has it now: restart_agent
            // restarts it once that's replaced (AgentBinary).
            record.move?.agentBinary = nil
            let kind = record.info.agent
            Task { [weak self] in
                let binary = await Self.containerAgentBinary(kind, in: box)
                guard let self, record.move.map({ ContainerRunner.key($0.agent) }) == agent else { return }
                record.move?.agentBinary = binary
                self.saveArchive()
            }
            return .success(())
        } catch {
            _ = containerRunner.ended(agent)
            let why = (error as? AgentJobRefusal)?.reason ?? (error as? LocalizedError)?.errorDescription ?? "\(error)"
            Self.log("container: \(agent) for \(record.info.title) (\(id)) didn't start: \(why)")
            // Moving back meanwhile: it ends now, without it.
            if isHandingBack(id) { handBackFailed(id, agent: agent, why: "its agent couldn't start in \(placed.named): \(why)") }
            guard record.move?.agent.lowercased() == agent, container(of: record) == placed else { return .failure(AgentJobRefusal(why)) }
            if first {
                moveBack(id, resume: move.resume, cwd: move.cwd, why: "it couldn't start in \(placed.named): \(why)", handBack: false)
            } else {
                // The container off, or without its way out: it carries on
                // when the container takes sessions again.
                let byContainer = await box.status().takesSessions == false
                guard record.move?.agent.lowercased() == agent, container(of: record) == placed else { return .failure(AgentJobRefusal(why)) }
                // A refusal is an answer; anything else may pass (the
                // container's own start failed, say).
                let failed = containerRunner.failedStarts[id] ?? 0
                if retrying, !byContainer, !(error is AgentJobRefusal), record.info.agentState == .starting, failed < containerRunner.startRetries.count {
                    containerRunner.failedStarts[id] = failed + 1
                    resumeInContainer(record, why: "trying again (\(failed + 1) of \(containerRunner.startRetries.count)), as it couldn't start, the agent in \(placed.named) of",
                                      after: containerRunner.startRetries[failed])
                    return .failure(AgentJobRefusal("It couldn't start in \(placed.named): \(why)"))
                }
                containerRunner.failedStarts[id] = nil
                holdInContainer(record, "Its agent couldn't start in \(placed.named): \(why). "
                    + (byContainer ? "It carries on when \(placed.named) starts again; " : "")
                    + "Start Agent tries again; Move Back brings it to this computer.", byContainer: byContainer)
            }
            return .failure(AgentJobRefusal("It couldn't start in \(placed.named): \(why)"))
        }
    }

    /// The container agent `agent` has ended with `status`: unless it was
    /// let go, its session's next agent started there, or the session
    /// stopped saying why (the container held stopped or unable to take
    /// it, or three quick ends in a row).
    func containerAgentEnded(_ agent: String, status: Int32) async {
        guard let placed = containerRunner.ended(agent) else { return }
        Self.log("container: \(agent) of \(placed.session) ended with \(status)\(placed.released ? " (let go)" : "")")
        guard !placed.released, let record = session(placed.session), wantsContainerAgent(record, agent) else { return }
        // What went with it. Asked of its process: the session's own turn
        // ends with the connection, and counts as begun by a message held
        // for the next one.
        let cut = (record.process as? HandingBackProcess)?.heardWorking == true
        let background = SessionRecord.backgroundProcesses(record.info.background)
        let lasted = containerRunner.now().timeIntervalSince(placed.started)
        let where_ = placed.container
        let state = await engine(for: where_)?.status()
        // Asked of the container meanwhile: still wanted?
        guard wantsContainerAgent(record, agent), let state else { return }
        let id = record.info.id
        if let held = state.held {
            containerRunner.quickEnds[id] = nil
            return holdInContainer(record, "Its agent in \(where_.named) ended, as \(held). It carries on when \(where_.named) starts again; "
                + "Start Agent carries it on there now; Move Back brings it to this computer.", byContainer: true, owing: (cut, background))
        }
        guard state.takesSessions else {
            containerRunner.quickEnds[id] = nil
            return holdInContainer(record, "Its agent in \(where_.named) ended, and the container can't take it now. "
                + Self.containerRefusal(state, where_), byContainer: true, owing: (cut, background))
        }
        // The container started again after it did: a restart (an image's
        // update, a crash), not an agent that didn't get going.
        let restartedUnder = (state.since ?? 0) > placed.started.timeIntervalSince1970
        let quick = !restartedUnder && lasted < ContainerRunner.quickEnd
        let count = quick ? (containerRunner.quickEnds[id] ?? 0) + 1 : 0
        containerRunner.quickEnds[id] = count
        if count >= ContainerRunner.quickEndsAllowed {
            containerRunner.quickEnds[id] = nil
            return holdInContainer(record, "Its agent in \(where_.named) ended \(count) times as it started (\(Self.lastEnd(of: record, status: status))); "
                + "its log is Containers/\(where_.folder)/logs/\(agent).log on the Visor volume. Start Agent tries again; Move Back brings it to this computer.")
        }
        let why = restartedUnder ? "carrying on, as \(where_.named) restarted under it, the agent of"
                                 : "carrying on, as its agent there ended (\(status)), the agent in \(where_.named) of"
        guard resumeInContainer(record, why: why, after: quick ? .seconds(count) : .zero), restartedUnder else { return }
        record.interrupted = cut
        record.lostBackground = background
        nudgeAfterContainer(record)
    }

    /// What `record` is owed after its container stopped under it (a turn
    /// cut short, background work lost) put first in its queue.
    private func nudgeAfterContainer(_ record: SessionRecord) {
        let nudge = record.interrupted ? Self.containerNudge
            : record.lostBackground.isEmpty ? nil : Self.backgroundNudge(record.lostBackground, when: "The container you run in")
        guard let nudge else { return }
        record.nudged()
        record.enqueue(nudge, images: [], first: true, origin: .system)
        saveArchive()
        broadcastSessions()
    }

    /// What was sent to `record` since its agent's connection ended, put
    /// back in its queue: it would go with the process that holds it.
    private func takeBackHeld(_ record: SessionRecord) {
        guard let held = (record.process as? HandingBackProcess)?.takeBackHeld(), !held.isEmpty else { return }
        let count = record.putBack(held)
        Self.log("\(record.info.title) (\(record.info.id)): \(count) message(s) no agent had yet wait for the next")
    }

    /// Whether `record`'s agent `agent` is still the one it should have
    /// running in the container.
    private func wantsContainerAgent(_ record: SessionRecord, _ agent: String) -> Bool {
        isInContainer(record) && record.move?.agent.lowercased() == ContainerRunner.key(agent) && !record.info.archived
            && !isHandingBack(record.info.id) && record.info.agentState != .stopped && record.info.agentState != .stopping
    }

    /// A container session's next agent: a new id (the one before may
    /// still be on its way out, and is let go), on the conversation it
    /// carries on, in the folder it worked in there, with its settings as
    /// they are now; started after `pause`. Starting, then running once
    /// its wrapper dials in. Without the engine (yet), it waits for it.
    @discardableResult
    func resumeInContainer(_ record: SessionRecord, why: String, after pause: Duration = .zero) -> Bool {
        guard var move = record.move, let placed = container(of: record) else { return false }
        takeBackHeld(record)
        // Marked for the version in use, it has it with this start.
        programMoves.remove(record.info.id)
        // The agent before is told to stop, and ended there if it doesn't.
        if !move.agent.isEmpty {
            record.process.stop()
            containerRunner.release(move.agent)
        }
        if let drivenProcess { record.replaceProcess(drivenProcess(record.info)) }
        record.heldByContainer = false
        move.agent = UUID().uuidString.lowercased()
        move.title = record.info.title
        move.model = record.info.model ?? ""
        move.effort = record.info.effort ?? ""
        move.skipPermissions = record.info.skipPermissions
        record.move = move
        endTurn(record, as: .starting)
        saveArchiveNow()
        broadcastSessions()
        guard engine(for: placed) != nil else {
            containerRunner.waiting.insert(record.info.id)
            Self.log("\(record.info.title) (\(record.info.id)) waits for \(placed.named), which this server doesn't have yet")
            return false
        }
        Self.log("\(why) \(record.info.title) (\(record.info.id)) as \(move.agent), carrying on \(move.resumeOnRunner)")
        Task { [weak self] in
            if pause > .zero { try? await Task.sleep(for: pause) }
            // Codex's thread takes one writer: the agent before has ended first.
            if record.info.agent == .codex, await self?.containerRunner.waitForLetGo(session: record.info.id) == false {
                Self.log("\(record.info.title) (\(record.info.id)): the agent before hasn't ended; \(move.agent) starts all the same")
            }
            // Stopped meanwhile: it stays so.
            guard let self, record.move?.agent == move.agent, self.container(of: record) == placed, record.info.agentState == .starting else { return }
            await self.startInContainer(record, first: false, retrying: true)
        }
        return true
    }

    /// A container session stopped, its agent's end said in a notice: it
    /// waits for Start Agent (or Move Back), or, `byContainer` (the
    /// container stopped, or couldn't take it), for the container to take
    /// sessions again (resumeHeldContainerSessions), and is then told of
    /// what its agent's end cut off (`owing`).
    private func holdInContainer(_ record: SessionRecord, _ words: String, byContainer: Bool = false,
                                 owing: (turn: Bool, background: [String]) = (false, [])) {
        Self.log("\(record.info.title) (\(record.info.id)): \(words)")
        record.heldByContainer = byContainer
        broadcast(record.apply(.notice(Self.dated(words))), session: record)
        endTurn(record, as: .stopped)
        takeBackHeld(record)
        record.interrupted = owing.turn
        record.lostBackground = owing.background
        saveArchiveNow()
        broadcastSessions()
    }

    /// The sessions placed in the container whose agents ran when this
    /// server last stopped (taken up from the sessions' store), started again in
    /// it, once the engine is given: each on its latest conversation, and
    /// one whose turn was cut short told to pick it up first, as a host
    /// session is.
    func resumeContainerSessions() {
        guard drivenProcess != nil else { return }
        let waiting = containerRunner.waiting
        containerRunner.waiting = []
        for id in waiting.sorted() {
            guard let record = session(id), let placed = container(of: record), !record.info.archived,
                  record.info.agentState != .stopped || record.heldByContainer else { continue }
            // In the admin container without a placement: takeUpAdmin takes
            // it out, rather than starting it there.
            if placed == .admin, !mayRunInAdmin(id) { continue }
            // Its container's engine not given yet: it waits on for it.
            guard engine(for: placed) != nil else {
                containerRunner.waiting.insert(id)
                continue
            }
            let held = record.heldByContainer, owed = (record.interrupted, record.lostBackground)
            if !held, let nudge = record.owedNudge {
                record.nudged()
                record.enqueue(nudge, images: [], first: true, origin: .system)
            }
            resumeInContainer(record, why: "carrying on, after the server's start, the agent in \(placed.named) of")
            // After it: ending the turn before clears what's owed.
            if held {
                (record.interrupted, record.lostBackground) = owed
                nudgeAfterContainer(record)
            }
        }
    }

    /// The sessions in `container` whose agents ended with it (stopped,
    /// turned off, or unable to take them), started again now that it takes
    /// sessions: after Start or Restart in Settings. A session the person
    /// stopped stays stopped.
    func resumeHeldContainerSessions(in container: PlacedContainer) {
        for record in sessions where record.heldByContainer && !record.info.archived && self.container(of: record) == container {
            containerRunner.waiting.insert(record.info.id)
        }
        if container == .sessions { askModelsAgain() }
        resumeContainerSessions()
    }

    /// `POST /api/sessions/<id>/moveToContainer`: the session, once its
    /// agent has started in the container.
    func restMoveToContainer(_ call: RESTCall) async -> HTTPResponse {
        switch await moveToContainer(call.parts[1]) {
        case .success:
            return .json(Envelope.sessions(session(call.parts[1]).map { [$0.info] } ?? []).encoded())
        case .failure(let refusal):
            return HTTPResponse(400, Envelope.error(refusal.reason).encoded())
        }
    }

    /// Whether `path` is `folder` or under it, with no `..` to leave it.
    static func isInside(_ path: String, _ folder: String) -> Bool {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return false }
        let base = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        return path == base || path.hasPrefix(base + "/")
    }
}

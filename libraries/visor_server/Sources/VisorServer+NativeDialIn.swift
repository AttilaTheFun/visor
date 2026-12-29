// Native sessions' agents, which dial in: a native session's agent runs
// under agent_protocol's agent-wrapper, which dials the server's driver as
// a container's wrapper does. The session is driven (its process the
// driver's DrivenProcess: its rows, turn state, approvals and questions
// come over the wrapper's stream) and stays this computer's
// (SessionPlacement.host; its move's runner NativeWrappers.runsOn). Until
// its agent starts, an idle session holds an IdleProcess; a server without
// a driver or agent-wrapper starts no agent, and says so.
//
// - The wrapper is the server's own child, which leads a session of its
//   own (setsid: AgentHosting.startWrapper), so it keeps the privacy
//   grants the app's children have and outlives the server. Its agent's
//   token (a JWT naming the session and the agent, as a container
//   agent's) goes on its standard input (AGENT_TOKEN_FD 0), never in its
//   environment or arguments. It dials the driver at its socket file
//   (`NativeWrappers.driverURL`, `unix://<path>`, agent_protocol 0.15.0;
//   VisorDriver.Listening's `socket`): no port, and only this user can
//   reach it; at its loopback port where the socket isn't served.
// - A restart or an update of the server leaves it working; it dials the
//   next launch's driver, which places its agent again from the session's
//   move (its id, its process id) and takes its session back by that id.
//   One that is gone (a quit, the computer restarted) is started again by
//   the session's next message, or at once if a turn was cut short. One
//   older than the wrapper the update ships is restarted onto it once its
//   session is idle (VisorServer+WrapperUpdate).
// - Stop Agent and Restart Agent end its wrapper (told to stop, then TERM
//   and KILL); a quit ends every wrapper, a relaunch leaves them.

import Foundation
import VisorAgent
import VisorProtocol
import VisorSystem

extension VisorServer {
    /// Whether a native agent can start now: a driver serving this server,
    /// and a wrapper to run.
    var dialsInNatively: Bool {
        drivenProcess != nil && nativeWrappers.driverURL != nil && nativeWrappers.program != nil
    }

    /// Whether `record` is a native session whose agent dials in.
    package func isDialIn(_ record: SessionRecord) -> Bool {
        record.driven && record.move?.runsOn == NativeWrappers.runsOn
    }

    /// The conversation a dial-in session's next agent carries on: the one
    /// its last agent said, else the one it began with ("" for none yet).
    func nativeConversation(of record: SessionRecord) -> String {
        guard let move = record.move else { return "" }
        return move.conversation.isEmpty ? move.resume : move.conversation
    }

    /// At an agent's start (launchAgent, or a message that starts one):
    /// true when the agent is, or is now being, started under agent-wrapper.
    /// An idle native session begins to dial in; a dial-in session with no
    /// wrapper running starts one. Without a driver or a wrapper, false.
    func startsNativeAgent(_ record: SessionRecord) -> Bool {
        guard !record.info.archived else { return false }
        if isDialIn(record) {
            if nativeWrappers.runs(session: record.info.id) { return true }
            return resumeNative(record, why: "starting the agent of")
        }
        // A fork or branch too: its wrapper makes the copy (agent-wrapper
        // 0.16's fork_session), and says the copy's id as its session.
        guard dialsInNatively, !record.driven, [AgentKind.claude, .codex].contains(record.info.agent) else { return false }
        let resume = record.process.resumeID ?? ""
        // Its rows come over the wrapper's stream from now: its file isn't
        // followed while it dials in.
        record.stopFollowing()
        if let drivenProcess { record.replaceProcess(drivenProcess(record.info)) }
        record.driven = true
        record.runsInContainer = false
        record.move = AgentJobMove(session: record.info.id, title: record.info.title, resume: resume, cwd: record.info.cwd,
                                   runsOn: NativeWrappers.runsOn)
        Self.log("\(record.info.title) (\(record.info.id)): its agent dials in under agent-wrapper from now"
            + (resume.isEmpty ? "" : ", carrying on \(resume)"))
        return resumeNative(record, why: "starting under agent-wrapper the agent of")
    }

    /// A dial-in session's next agent: the one before told to stop and let
    /// go, then a new id, on the conversation it carries on, with its
    /// settings as they are now, its wrapper started after `pause`.
    /// Starting, then running once its wrapper dials in. With no driver or
    /// wrapper here now, the session goes back to idle (false), saying so
    /// when its agent is next asked to start.
    @discardableResult
    func resumeNative(_ record: SessionRecord, why: String, after pause: Duration = .zero) -> Bool {
        guard var move = record.move, isDialIn(record) else { return false }
        if !move.agent.isEmpty { record.process.stop() }
        nativeWrappers.release(session: record.info.id)
        guard dialsInNatively else {
            leaveDialIn(record)
            return false
        }
        if let drivenProcess { record.replaceProcess(drivenProcess(record.info)) }
        move.resume = nativeConversation(of: record)
        move.conversation = ""
        move.agent = UUID().uuidString.lowercased()
        move.title = record.info.title
        move.model = record.info.model ?? ""
        move.effort = record.info.effort ?? ""
        move.skipPermissions = withPermissions(record.info).skipPermissions
        move.wrapperPID = 0
        record.move = move
        // Its resume command carries on the conversation it now resumes.
        record.refreshResume()
        endTurn(record, as: .starting)
        Self.log("\(why) \(record.info.title) (\(record.info.id)) under agent-wrapper as \(move.agent)"
            + (move.resume.isEmpty ? "" : ", carrying on \(move.resume)"))
        saveArchiveNow()
        broadcastSessions()
        // Codex's thread takes one writer: the agent before has ended first.
        let waits = record.info.agent == .codex && nativeWrappers.isLeaving(session: record.info.id)
        if pause > .zero || waits {
            Task { [weak self] in
                if pause > .zero { try? await Task.sleep(for: pause) }
                if waits, await self?.nativeWrappers.waitForLetGo(session: record.info.id) == false {
                    Self.log("\(record.info.title) (\(record.info.id)): the agent before hasn't ended; \(move.agent) starts all the same")
                }
                // Stopped meanwhile, or another started: not this one.
                guard let self, self.wantsNative(record, move.agent) else { return }
                self.startNativeWrapper(record)
            }
        } else {
            startNativeWrapper(record)
        }
        return true
    }

    /// `record`'s move's agent started under agent-wrapper: known to the
    /// wrappers first (it may dial in at once), with its own token, in the
    /// session's folder, and watched to its end. One that can't start stops
    /// its session, saying why.
    @discardableResult
    func startNativeWrapper(_ record: SessionRecord) -> Bool {
        guard let move = record.move, !move.agent.isEmpty, isDialIn(record) else { return false }
        guard let driver = nativeWrappers.driverURL, let program = nativeWrappers.program, let hosting = ServerPlatform.current.agentHosts else {
            return holdNative(record, "Its agent can't start under agent-wrapper here: there is no driver or no agent-wrapper.")
        }
        let info = record.info
        // Never two agents on one conversation, whatever asked for this one.
        if let running = nativeWrappers.running(session: info.id) {
            Self.log("native: \(move.agent) not started for \(info.title) (\(info.id)): its agent \(running.agent) already runs (pid \(running.pid))")
            return true
        }
        if let other = otherOnConversation(of: record) {
            return holdNative(record, "Its agent didn't start: the agent of \(other.info.title) is working in the same conversation. "
                + "Stop that one, then Start Agent.")
        }
        if let refusal = routeRefusal(info.route, for: info.agent) { return holdNative(record, refusal) }
        let agent = NativeWrappers.key(move.agent)
        let folder = (info.cwd as NSString).expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        // Its folder not there (and not made): said as such, not as the
        // wrapper missing (the spawn's chdir fails the same way).
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
            Self.log("native: the agent of \(info.title) (\(info.id)) didn't start: its folder \(folder) isn't on this computer")
            return holdNative(record, "Its agent couldn't start: its folder, \(folder), isn't on this computer. "
                + "Locate the folder (its project's settings) if it moved, then Start Agent.")
        }
        // The folder may have been renamed since this conversation began:
        // its history put where the folder looks now.
        if !move.resume.isEmpty { harnesses.harness(for: info.agent)?.adoptHistory(id: move.resume, cwd: info.cwd) }
        let tool = info.agent == .codex ? "codex" : "claude"
        var job: [String: Any] = ["agent": agent, "dispatcherURL": driver, "title": info.title, "harness": info.route?.harness(of: info.agent) ?? tool, "workingDirectory": folder,
                                  "driverURL": driver, "skipPermissions": move.skipPermissions, "labels": [String]()]
        if !move.model.isEmpty { job["model"] = move.model }
        if !move.effort.isEmpty { job["effort"] = move.effort }
        if !move.resume.isEmpty { job["resumeSessionID"] = move.resume }
        // A fork or branch not yet made: the wrapper copies the
        // conversation (from a point of it for a branch), never carrying on
        // the one forked from.
        if let fork = record.pendingFork, !move.resume.isEmpty {
            job["forkSession"] = true
            if let at = fork.at { job["forkAt"] = at }
        }
        // The memory guard's limit.
        if AgentChildren.memoryLimit > 0 { job["memoryLimit"] = NSNumber(value: AgentChildren.memoryLimit) }
        let json = (try? JSONSerialization.data(withJSONObject: job, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        // A native agent's environment (ToolPath's, and this computer's
        // agents/<kind>.env), with none of a runner's contract inherited,
        // then the wrapper's own: its token on its standard input alone.
        var environment = ToolPath.environment().filter { !$0.key.hasPrefix("AGENT_") }
        // The agents file's settings, but git's identity's for a session
        // acting as the owner (VisorServer+GitIdentity).
        environment.merge(Self.agentFileEnvironment(AgentEnvironmentFile.read(info.agent), for: info)) { _, file in file }
        environment["VISOR_SESSION"] = info.id
        environment["AGENT_ID"] = "\(agent)@\(driver)"
        environment["AGENT_JOB"] = json
        environment["AGENT_DRIVER_URL"] = driver
        environment["AGENT_RUNNER"] = NativeWrappers.runsOn
        environment["AGENT_TOKEN_FD"] = "0"
        environment["AGENT_IN_CONTAINER"] = ServerPlatform.current.host.inContainer ? "1" : "0"
        let found = ToolPath.resolve(tool)
        if let found { environment[tool == "codex" ? "AGENT_WRAPPER_CODEX" : "AGENT_WRAPPER_CLAUDE"] = found }
        // The wrapper finds a route's program on its PATH.
        if let route = info.route.flatMap({ ToolPath.resolve($0.rawValue) }) {
            environment["PATH"] = ToolPath.searchPath(environment["PATH"] ?? "", then: [(route as NSString).deletingLastPathComponent], separator: ":")
        }
        let logs = HostFolders.dataFolder.appendingPathComponent("wrappers", isDirectory: true)
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        nativeWrappers.place(agent, session: info.id)
        let start = WrapperStart(program: program, environment: environment, directory: folder, input: nativeWrappers.token(for: agent),
                                 log: logs.appendingPathComponent("\(agent).log").path)
        let pid: Int32
        do {
            pid = try hosting.startWrapper(start)
        } catch {
            _ = nativeWrappers.ended(agent)
            let why = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            Self.log("native: \(agent) for \(info.title) (\(info.id)) didn't start: \(why)")
            return holdNative(record, "Its agent couldn't start under agent-wrapper: \(why). Start Agent tries again.")
        }
        nativeWrappers.started(agent, pid: pid, watching: watchWrapper(agent, pid: pid))
        record.move?.wrapperPID = pid
        // What its agent runs, as it's installed now: restart_agent restarts
        // it once that's replaced (AgentBinary).
        record.move?.agentBinary = found.flatMap(AgentBinary.read)
        Self.log("native: \(agent) started for \(info.title) (\(info.id)) under \(program), pid \(pid), dialling \(driver)")
        saveArchiveNow()
        return true
    }

    /// Another session whose agent runs here now on the conversation
    /// `record`'s would carry on. One that is to copy it (a fork not yet
    /// made), either way round, isn't on it.
    private func otherOnConversation(of record: SessionRecord) -> SessionRecord? {
        let conversation = nativeConversation(of: record)
        guard !conversation.isEmpty, record.pendingFork == nil else { return nil }
        return sessions.first { other in
            other !== record && other.info.agent == record.info.agent && isDialIn(other) && other.pendingFork == nil
                && nativeConversation(of: other) == conversation && nativeWrappers.runs(session: other.info.id)
        }
    }

    /// Watches `agent`'s wrapper, `pid`, for its end, until it ends or the
    /// watch is cancelled (this launch is going).
    private func watchWrapper(_ agent: String, pid: Int32) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                if let status = ServerPlatform.current.agentHosts?.wrapperEnded(pid) {
                    if let self, let placed = self.nativeWrappers.agents[NativeWrappers.key(agent)], let record = self.session(placed.session) { await self.hearOut(record) }
                    guard !Task.isCancelled else { return }
                    self?.nativeWrapperEnded(agent, status: status)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// `agent`'s wrapper has ended with `status`: unless it was let go, its
    /// session's next agent is started, or the session stopped, saying
    /// why, after three quick ends in a row.
    func nativeWrapperEnded(_ agent: String, status: Int32) {
        guard let placed = nativeWrappers.ended(agent) else { return }
        Self.log("native: \(agent) of \(placed.session) ended with \(status)\(placed.released ? " (let go)" : "")")
        guard !placed.released, let record = session(placed.session), wantsNative(record, agent) else { return }
        let id = record.info.id, end = AgentEnd(of: record)
        let quick = nativeWrappers.now().timeIntervalSince(placed.started) < NativeWrappers.quickEnd
        let count = quick ? (nativeWrappers.quickEnds[id] ?? 0) + 1 : 0
        nativeWrappers.quickEnds[id] = count
        if count >= NativeWrappers.quickEndsAllowed {
            nativeWrappers.quickEnds[id] = nil
            holdNative(record, "Its agent under agent-wrapper ended \(count) times as it started "
                + "(\(Self.lastEnd(of: record, status: status))); its log is "
                + "wrappers/\(agent).log in Visor's data folder. Start Agent tries again.")
            owe(end, to: record)
            return
        }
        guard resumeNative(record, why: "carrying on, as its wrapper ended (\(status)), the agent of", after: quick ? .seconds(count) : .zero) else { return }
        owe(end, to: record)
        tellWhatItIsOwed(record)
    }

    /// How an agent's last quick end is told: with what its wrapper said of it, if it did.
    static func lastEnd(of record: SessionRecord, status: Int32) -> String {
        let said = "The agent ended: "
        guard let words = record.error, words.hasPrefix(said) else { return "the last with \(status)" }
        let why = words.dropFirst(said.count)
        return "the last: " + (why.hasSuffix(".") ? why.dropLast() : why)
    }

    /// Whether `agent` is still the one `record` should have running.
    private func wantsNative(_ record: SessionRecord, _ agent: String) -> Bool {
        isDialIn(record) && record.move.map { NativeWrappers.key($0.agent) } == NativeWrappers.key(agent) && !record.info.archived
            && record.info.agentState != .stopped && record.info.agentState != .stopping
    }

    /// A dial-in session stopped, why said in a notice: false.
    @discardableResult
    private func holdNative(_ record: SessionRecord, _ words: String) -> Bool {
        Self.log("\(record.info.title) (\(record.info.id)): \(words)")
        broadcast(record.apply(.notice(Self.dated(words))), session: record)
        endTurn(record, as: .stopped)
        saveArchiveNow()
        broadcastSessions()
        return false
    }

    private static let oriSignedOut = "ORI_CLI_OPENROUTER_CREDENTIAL_MISSING"

    /// Its agent ended for want of a sign-in to the route it goes by, as
    /// Ori's error code says (agent-wrapper has it in an end's reason, from
    /// 0.21.1; without it, a failed start like any other): the session
    /// stopped at once, saying what to do, not started again to say the
    /// same. The key in Settings is the Sessions container's alone: an
    /// agent here would hold it.
    func holdSignedOut(_ record: SessionRecord, saying words: String) {
        guard record.info.route == .ori, isDialIn(record), words.contains(Self.oriSignedOut) else { return }
        nativeWrappers.release(record.move?.agent ?? "")
        holdNative(record, "\(record.info.agentTitle) isn't signed in to OpenRouter on this computer. Run `ori login` in its Terminal, then Start Agent.")
    }

    /// The dial-in session idle again, at once: its wrapper let go (told to
    /// stop already by whoever asked), its process an idle one on the
    /// conversation it carries on, its file followed again.
    func leaveDialIn(_ record: SessionRecord) {
        guard isDialIn(record) else { return }
        let resume = nativeConversation(of: record)
        nativeWrappers.release(session: record.info.id)
        noteAgentWent(record)
        record.driven = false
        record.move = nil
        record.replaceProcess(makeProcess(record.info, resume: resume.isEmpty ? nil : resume))
        record.refreshResume()
        record.followFile()
        Self.log("\(record.info.title) (\(record.info.id)): its agent no longer dials in here"
            + (resume.isEmpty ? "" : ", carrying on \(resume)"))
        saveArchiveNow()
        broadcastSessions()
    }

    /// As leaveDialIn, once its wrapper has ended (within five seconds):
    /// before the session moves (to the Sessions container, to a runner),
    /// which takes it from here.
    func leaveDialInWhenEnded(_ record: SessionRecord) async {
        guard isDialIn(record) else { return }
        let id = record.info.id
        record.process.stop()
        nativeWrappers.release(session: id)
        let until = ContinuousClock.now + .seconds(5)
        while nativeWrappers.holds(record.move?.agent ?? ""), ContinuousClock.now < until { try? await Task.sleep(for: .milliseconds(100)) }
        leaveDialIn(record)
    }

    /// At the driver's start: a dial-in session's wrapper, if one an earlier
    /// launch started still runs, placed again by its agent's id and
    /// watched, so it is taken back when it dials (and its agent started
    /// again if it doesn't within NativeWrappers.redialGrace). One that is
    /// gone starts with the session's next message, or now if a turn was
    /// cut short.
    func takeUpDialIn(_ record: SessionRecord) {
        record.runsInContainer = false
        guard let move = record.move, !record.info.archived, record.info.agentState != .stopped else { return }
        let agent = NativeWrappers.key(move.agent)
        let pid = move.wrapperPID
        if !agent.isEmpty, pid > 0, let hosting = ServerPlatform.current.agentHosts, hosting.wrapperEnded(pid) == nil {
            nativeWrappers.place(agent, session: record.info.id, pid: pid)
            nativeWrappers.started(agent, pid: pid, watching: watchWrapper(agent, pid: pid))
            // Its agent works on, and what it runs in the background with it.
            record.lostBackground = []
            record.info.agentState = .starting
            Self.log("native: \(agent) of \(record.info.title) (\(record.info.id)) still runs (pid \(pid)): waiting for it to dial back")
            Task { [weak self] in
                try? await Task.sleep(for: NativeWrappers.redialGrace)
                guard let self, self.wantsNative(record, agent), record.info.agentState == .starting else { return }
                self.resumeNative(record, why: "starting again, as its wrapper didn't dial back, the agent of")
            }
            return
        }
        if record.info.agentState == .starting { record.info.agentState = .running }
        guard let nudge = record.owedNudge else { return }
        record.nudged()
        record.enqueue(nudge, images: [], first: true, origin: .system)
        resumeNative(record, why: "carrying on, after the server's start, the agent of")
    }
}

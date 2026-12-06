// Native sessions whose agents dial in (ServerSettings.nativeAgentsDialIn,
// off unless turned on; VISOR_NATIVE_AGENTS_DIAL_IN overrides it): a native
// session's agent runs under agent_protocol's agent-wrapper, which dials
// the server's driver as a container's wrapper does, rather than under
// visor-agent-host with the server's own adapters. The session is driven
// (its process the driver's DrivenProcess: its rows, turn state, approvals
// and questions come over the wrapper's stream) and stays this computer's
// (SessionPlacement.host; its move's runner NativeWrappers.runsOn).
//
// - The setting is taken at each agent's start: an agent running on the
//   host path keeps it until its next start (launchAgent, or the send that
//   starts one), and a dial-in session goes back to the host path at its
//   next start once the setting is off.
// - The wrapper is the server's own child, which leads a session of its
//   own (setsid: AgentHosting.startWrapper), as visor-agent-host does, so
//   it keeps the privacy grants the app's children have and outlives the
//   server. Its agent's token (a JWT naming the session and the agent, as a
//   container agent's) goes on its standard input (AGENT_TOKEN_FD 0),
//   never in its environment or arguments. It dials the driver at its
//   socket file (`NativeWrappers.driverURL`, `unix://<path>`, agent_protocol
//   0.15.0; VisorDriver.Listening's `socket`): no port, and only this user
//   can reach it; at its loopback port where the socket isn't served.
// - A restart or an update of the server leaves it working; it dials the
//   next launch's driver, which places its agent again from the session's
//   move (its id, its process id) and takes its session back by that id.
//   One that is gone (a quit, the computer restarted) is started again by
//   the session's next message, or at once if a turn was cut short.
// - Stop Agent and Restart Agent end its wrapper (told to stop, then TERM
//   and KILL) as they end a host; a quit ends every wrapper, a relaunch
//   leaves them.

import Foundation
import VisorAgent
import VisorProtocol
import VisorSystem

extension VisorServer {
    /// Whether native sessions' agents dial in, as the server was set:
    /// VISOR_NATIVE_AGENTS_DIAL_IN when it is set (0, false, no or off is
    /// off; anything else on), else the setting.
    static func nativeAgentsDialIn(_ settings: ServerSettings, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        dialInSet(in: environment) ?? settings.nativeAgentsDialIn
    }

    /// What VISOR_NATIVE_AGENTS_DIAL_IN says, when it is set.
    public static func dialInSet(in environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool? {
        guard let given = environment["VISOR_NATIVE_AGENTS_DIAL_IN"]?.trimmingCharacters(in: .whitespaces).lowercased(),
              !given.isEmpty else { return nil }
        return !["0", "false", "no", "off"].contains(given)
    }

    /// Whether a native agent started now dials in: set so, with a driver
    /// serving this server and a wrapper to run.
    var dialsInNatively: Bool {
        Self.nativeAgentsDialIn(settings) && drivenProcess != nil && nativeWrappers.driverURL != nil && nativeWrappers.program != nil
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
    /// A host session whose agent isn't running begins to dial in, if the
    /// server is set so; a dial-in session with no wrapper running starts
    /// one, or, set otherwise now, goes back to the host path (false).
    func startsNativeAgent(_ record: SessionRecord) -> Bool {
        guard !record.info.archived else { return false }
        if isDialIn(record) {
            if nativeWrappers.runs(session: record.info.id) { return true }
            return resumeNative(record, why: "starting the agent of")
        }
        // A fork or branch too: its wrapper makes the copy (agent-wrapper
        // 0.16's fork_session), and says the copy's id as its session.
        guard dialsInNatively, !record.driven, [AgentKind.claude, .codex].contains(record.info.agent),
              record.process.processID == nil else { return false }
        let resume = record.process.resumeID ?? ""
        // Its rows come over the wrapper's stream from now: the file the
        // host's agent wrote isn't followed while it dials in.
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
    /// Starting, then running once its wrapper dials in. With the server
    /// set otherwise now, the session goes back to the host path instead
    /// (false), its agent started there by whoever asked.
    @discardableResult
    func resumeNative(_ record: SessionRecord, why: String, after pause: Duration = .zero) -> Bool {
        guard var move = record.move, isDialIn(record) else { return false }
        if !move.agent.isEmpty {
            record.process.stop()
            nativeWrappers.release(move.agent)
        }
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
        if record.info.busy {
            broadcast(record.apply(.activity(nil)), session: record)
            handle(.busy(false), from: record)
        }
        setAgentState(record, .starting)
        Self.log("\(why) \(record.info.title) (\(record.info.id)) under agent-wrapper as \(move.agent)"
            + (move.resume.isEmpty ? "" : ", carrying on \(move.resume)"))
        saveArchiveNow()
        broadcastSessions()
        if pause > .zero {
            Task { [weak self] in
                try? await Task.sleep(for: pause)
                guard let self, record.move?.agent == move.agent, self.isDialIn(record) else { return }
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
        let agent = NativeWrappers.key(move.agent)
        let folder = (info.cwd as NSString).expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        // The folder may have been renamed since this conversation began:
        // its history put where the folder looks now, as for a host's agent.
        if !move.resume.isEmpty { harnesses.harness(for: info.agent)?.adoptHistory(id: move.resume, cwd: info.cwd) }
        let tool = info.agent == .codex ? "codex" : "claude"
        var job: [String: Any] = ["agent": agent, "dispatcherURL": driver, "title": info.title, "harness": tool, "workingDirectory": folder,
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
        // The memory guard's limit, as the host's agents have it.
        if AgentChildren.memoryLimit > 0 { job["memoryLimit"] = NSNumber(value: AgentChildren.memoryLimit) }
        let json = (try? JSONSerialization.data(withJSONObject: job, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        // A native agent's environment (ToolPath's, and this computer's
        // agents/<kind>.env), with none of a runner's contract inherited,
        // then the wrapper's own: its token on its standard input alone.
        var environment = ToolPath.environment().filter { !$0.key.hasPrefix("AGENT_") }
        environment.merge(AgentEnvironmentFile.read(info.agent)) { _, file in file }
        environment["VISOR_SESSION"] = info.id
        environment["AGENT_ID"] = "\(agent)@\(driver)"
        environment["AGENT_JOB"] = json
        environment["AGENT_DRIVER_URL"] = driver
        environment["AGENT_RUNNER"] = NativeWrappers.runsOn
        environment["AGENT_TOKEN_FD"] = "0"
        environment["AGENT_IN_CONTAINER"] = ServerPlatform.current.host.inContainer ? "1" : "0"
        if let found = ToolPath.resolve(tool) { environment[tool == "codex" ? "AGENT_WRAPPER_CODEX" : "AGENT_WRAPPER_CLAUDE"] = found }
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
        Self.log("native: \(agent) started for \(info.title) (\(info.id)) under \(program), pid \(pid), dialling \(driver)")
        saveArchiveNow()
        return true
    }

    /// Watches `agent`'s wrapper, `pid`, for its end, until it ends or the
    /// watch is cancelled (this launch is going).
    private func watchWrapper(_ agent: String, pid: Int32) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                if let status = ServerPlatform.current.agentHosts?.wrapperEnded(pid) {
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
        let id = record.info.id
        let quick = nativeWrappers.now().timeIntervalSince(placed.started) < NativeWrappers.quickEnd
        let count = quick ? (nativeWrappers.quickEnds[id] ?? 0) + 1 : 0
        nativeWrappers.quickEnds[id] = count
        if count >= NativeWrappers.quickEndsAllowed {
            nativeWrappers.quickEnds[id] = nil
            holdNative(record, "Its agent under agent-wrapper ended \(count) times as it started (the last with \(status)); its log is "
                + "wrappers/\(agent).log in Visor's data folder. Start Agent tries again.")
            return
        }
        resumeNative(record, why: "carrying on, as its wrapper ended (\(status)), the agent of", after: quick ? .seconds(count) : .zero)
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
        if record.info.busy {
            broadcast(record.apply(.activity(nil)), session: record)
            handle(.busy(false), from: record)
        }
        setAgentState(record, .stopped)
        saveArchiveNow()
        broadcastSessions()
        return false
    }

    /// The dial-in session on the host path again, at once: its wrapper let
    /// go (told to stop already by whoever asked), its process the host's
    /// on the conversation it carries on, its file followed again.
    func leaveDialIn(_ record: SessionRecord) {
        guard isDialIn(record) else { return }
        let resume = nativeConversation(of: record)
        nativeWrappers.release(session: record.info.id)
        record.driven = false
        record.move = nil
        record.replaceProcess(makeProcess(record.info, resume: resume.isEmpty ? nil : resume))
        record.refreshResume()
        record.followFile()
        Self.log("\(record.info.title) (\(record.info.id)): its agent runs under visor-agent-host again"
            + (resume.isEmpty ? "" : ", carrying on \(resume)"))
        saveArchiveNow()
        broadcastSessions()
    }

    /// As leaveDialIn, once its wrapper has ended (within five seconds):
    /// before the session moves (to the Sessions container, to a runner),
    /// which takes it from the host path.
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
        guard record.interrupted else { return }
        record.interrupted = false
        record.enqueue(Self.resumeNudge, images: [], first: true, origin: .system)
        resumeNative(record, why: "carrying on, after the server's start, the agent of")
    }
}

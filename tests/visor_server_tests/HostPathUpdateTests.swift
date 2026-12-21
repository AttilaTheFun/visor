// The update from a build that still ran agents on the old host path
// (VisorServer+HostPathUpdate): a session written down with such an agent
// (its `agentPID`, its `host`) has that agent ended once, then its agent
// started under agent-wrapper on its conversation; one whose turn was cut
// short carries it on. Then the pid and the host are cleared. And what the
// old path left in the agents' folder goes.

import ClaudeTranscript
import Foundation
import Synchronization
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

/// Starts nothing: each wrapper's start written down, every one running
/// until the test ends.
private final class RecordingHosting: AgentHosting {
    let program: String
    let starts = Mutex<[WrapperStart]>([])
    let over = Mutex(false)

    init(program: String) { self.program = program }

    @MainActor func startWrapper(_ start: WrapperStart) throws -> Int32 {
        starts.withLock { $0.append(start) }
        return 2_147_480_123
    }

    func wrapperEnded(_ pid: Int32) -> Int32? { over.withLock { $0 } ? 0 : nil }
}

/// The server's log lines, as said.
private final class Lines: Sendable {
    let lines = Mutex<[String]>([])
}

/// A dial-in session's process as the server holds it.
@MainActor
private final class WrapperStream: AgentProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = true
    var model: String?
    var effort: String?
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var sent: [String] = []

    init() { (events, _) = AsyncStream.makeStream() }

    func send(_ text: String) throws { sent.append(text) }
    func start() throws {}
    func interrupt() {}
    func stop() {}
    func end(within deadline: Duration) async {}
}

extension ServerTests {
@Suite @MainActor final class HostPathUpdateTests {
    private var root: URL!
    private var hosting: RecordingHosting!

    init() throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-host-path-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        // agent-wrapper beside the "host" program, as in the app's Helpers.
        let helpers = root.appendingPathComponent("Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let wrapper = helpers.appendingPathComponent("agent-wrapper")
        _ = FileManager.default.createFile(atPath: wrapper.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        hosting = RecordingHosting(program: helpers.appendingPathComponent("visor-agent-host").path)
    }

    isolated deinit {
        hosting.over.withLock { $0 = true }
        ServerPlatform.current.agentHosts = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// An old agent: a process whose command line names claude and its
    /// conversation, as endOrphan checks before it ends one.
    private func oldAgent(_ conversation: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 60; : claude --resume \(conversation)"]
        try process.run()
        return process
    }

    /// A process running `script` under /bin/sh in `folder` (else the
    /// tests'): what its command line names is what follows `sleep 60; :`.
    private func running(_ script: String, in folder: URL? = nil) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        if let folder { process.currentDirectoryURL = folder }
        try process.run()
        return process
    }

    private func folder(_ name: String) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// `sessions`, as the build before left them (each with its old
    /// agent's pid), read by a new server: it and what it logged, once
    /// each session has been moved.
    private func update(_ sessions: [SessionRecord]) async throws -> (server: VisorServer, logged: [String]) {
        let before = VisorServer(port: ServerTestCase.freePort())
        before.sessions = sessions
        before.saveArchiveNow()
        before.stop()
        let logged = Lines()
        ServerPlatform.current.log = { line in logged.lines.withLock { $0.append(line) } }
        ServerPlatform.current.agentHosts = hosting
        let server = VisorServer(port: ServerTestCase.freePort())
        server.drivenProcess = { _ in WrapperStream() }
        server.nativeWrappers.driverURL = "unix:///tmp/visor-host-path-test.sock"
        func moved() -> Int { logged.lines.withLock { $0.filter { $0.contains("runs under agent-wrapper from now") }.count } }
        await until(60) { moved() == sessions.count }
        #expect(moved() == sessions.count, "every session moved")
        return (server, logged.lines.withLock { $0 })
    }

    private func until(_ seconds: Double = 10, _ done: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func sessionsOnTheHostPathAreEndedOnceAndStartedUnderTheWrapper() async throws {
        let idleAgent = try oldAgent("conv-idle")
        defer { if idleAgent.isRunning { idleAgent.terminate() } }

        // As the build before left them: an idle session whose agent ran
        // under its host, and one whose turn its restart cut short, its
        // agent gone already.
        let before = VisorServer(port: ServerTestCase.freePort())
        let idle = SessionRecord(info: SessionInfo(id: "idle", agent: .claude, cwd: "/tmp", title: "Idle", created: 0),
                                 process: IdleProcess(agent: .claude, cwd: "/tmp", skipPermissions: true, resume: "conv-idle"), entries: [])
        idle.hostPathAgent = (idleAgent.processIdentifier, HostPathAgent(socket: "/tmp/h-00000001.sock", line: 3))
        let owed = SessionRecord(info: SessionInfo(id: "owed", agent: .claude, cwd: "/tmp", title: "Owed", created: 1),
                                 process: IdleProcess(agent: .claude, cwd: "/tmp", skipPermissions: true, resume: "conv-owed"), entries: [])
        owed.hostPathAgent = (2_147_480_001, nil)
        owed.interrupted = true
        before.sessions = [idle, owed]
        before.saveArchiveNow()
        before.stop()
        let rows = try SessionStore(path: VisorServer.storeURL.path).rows()
        let written = try JSONDecoder().decode(StoredSession.self, from: Data(try #require(rows.first { $0.id == "idle" }).stored.utf8))
        #expect(written.agentPID == idleAgent.processIdentifier && written.host?.socket == "/tmp/h-00000001.sock", "kept until it's moved")

        ServerPlatform.current.agentHosts = hosting
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        server.drivenProcess = { _ in WrapperStream() }
        server.nativeWrappers.driverURL = "unix:///tmp/visor-host-path-test.sock"

        await until { self.hosting.starts.withLock { $0.count } == 2 }
        idleAgent.waitUntilExit()
        #expect(!idleAgent.isRunning, "the old agent ended")
        let starts = hosting.starts.withLock { $0 }
        #expect(starts.count == 2, "each session's agent started under agent-wrapper, once")
        let jobs = starts.compactMap { $0.environment["AGENT_JOB"] }
        #expect(jobs.contains { $0.contains(#""resumeSessionID":"conv-idle""#) }, "on its conversation")
        #expect(jobs.contains { $0.contains(#""resumeSessionID":"conv-owed""#) })
        let movedIdle = try #require(server.session("idle"))
        let movedOwed = try #require(server.session("owed"))
        #expect(server.isDialIn(movedIdle) && server.isDialIn(movedOwed))
        #expect(movedIdle.hostPathAgent == nil && movedOwed.hostPathAgent == nil)
        #expect(!movedIdle.held && !movedOwed.held)
        #expect((movedOwed.process as? WrapperStream)?.sent.first?.contains("restarted") == true, "the cut turn carried on")
        #expect((movedIdle.process as? WrapperStream)?.sent.isEmpty == true, "an idle one is only started")

        server.saveArchiveNow()
        for row in try SessionStore(path: VisorServer.storeURL.path).rows() {
            let stored = try JSONDecoder().decode(StoredSession.self, from: Data(row.stored.utf8))
            #expect(stored.agentPID == nil && stored.host == nil, "cleared: \(row.id)")
        }
    }

    /// A turn is waited for only while its pid is still that agent: a pid
    /// since given to another process (here, one that names no agent) ends
    /// the wait at once, never holding the session the whole limit; the
    /// agent itself is waited for.
    @Test func aTurnIsWaitedForOnlyWhileItsPidIsThatAgent() async throws {
        let conversation = UUID().uuidString.lowercased()
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sh")
        other.arguments = ["-c", "sleep 60"]
        try other.run()
        defer { other.terminate() }
        let started = ContinuousClock.now
        let held = await VisorServer.waitForHostPathTurn(pid: other.processIdentifier, agent: .claude, resume: conversation, cwd: "/tmp",
                                                         within: .seconds(20), every: .milliseconds(100))
        #expect(!held && ContinuousClock.now - started < .seconds(5), "another process's pid: not waited for")

        let agent = try oldAgent(conversation)
        defer { agent.terminate() }
        let waited = ContinuousClock.now
        _ = await VisorServer.waitForHostPathTurn(pid: agent.processIdentifier, agent: .claude, resume: conversation, cwd: "/tmp",
                                                  within: .seconds(1), every: .milliseconds(100))
        #expect(ContinuousClock.now - waited >= .seconds(1), "the agent itself: waited for, up to the limit")

        // One started fresh, its conversation in no command line: told by
        // its folder, the session's.
        let project = try folder("project")
        let fresh = try running("sleep 60; : claude -p", in: project)
        defer { fresh.terminate() }
        let freshWaited = ContinuousClock.now
        let freshHeld = await VisorServer.waitForHostPathTurn(pid: fresh.processIdentifier, agent: .claude, resume: conversation, cwd: project.path,
                                                              within: .seconds(1), every: .milliseconds(100))
        #expect(!freshHeld && ContinuousClock.now - freshWaited >= .seconds(1), "waited for, its log not ended")
        let elsewhere = ContinuousClock.now
        _ = await VisorServer.waitForHostPathTurn(pid: fresh.processIdentifier, agent: .claude, resume: conversation, cwd: root.path,
                                                  within: .seconds(20), every: .milliseconds(100))
        #expect(ContinuousClock.now - elsewhere < .seconds(5), "in another folder: not that agent, not waited for")
    }

    /// An old agent is told by its pid and a command line naming claude
    /// or codex, and then its conversation in that command line or, where
    /// it names none (started fresh; Codex's app-server), the session's
    /// folder as its working folder. A pid since given to another process,
    /// in that folder or not, or an agent in another folder, is left
    /// alone, and the log never says it ended.
    @Test func oldAgentsAreToldByTheirConversationOrTheirFolder() async throws {
        let project = try folder("project")
        let fresh = try running("sleep 60; : claude -p --output-format stream-json", in: project)
        let resumed = try oldAgent("conv-resumed")
        let codex = try running("sleep 60; : codex app-server", in: project)
        let reused = try running("sleep 60", in: project)
        let elsewhere = try running("sleep 60; : claude -p", in: try folder("other"))
        let all = [fresh, resumed, codex, reused, elsewhere]
        defer { for process in all where process.isRunning { process.terminate() } }
        func session(_ id: String, _ agent: AgentKind, _ process: Process) -> SessionRecord {
            let record = SessionRecord(info: SessionInfo(id: id, agent: agent, cwd: project.path, title: id, created: 0),
                                       process: IdleProcess(agent: agent, cwd: project.path, skipPermissions: true, resume: "conv-\(id)"), entries: [])
            record.hostPathAgent = (process.processIdentifier, nil)
            return record
        }
        let (server, logged) = try await update([session("fresh", .claude, fresh), session("resumed", .claude, resumed),
                                                 session("codex", .codex, codex), session("reused", .claude, reused),
                                                 session("elsewhere", .claude, elsewhere)])
        defer { server.stop() }
        func said(_ id: String) -> String { logged.first { $0.contains("(\(id)): its agent on the old host path") } ?? "" }
        // Asked of the system (an ended one may be left unreaped a while,
        // which it tells from a running one).
        func runs(_ process: Process) -> Bool { ServerPlatform.current.processes.isRunning(process.processIdentifier) }
        for (id, process) in [("fresh", fresh), ("resumed", resumed), ("codex", codex)] {
            await until { !runs(process) }
            #expect(!runs(process), "\(id): ended")
            #expect(said(id).contains("(pid \(process.processIdentifier)) ended;"), "\(said(id))")
        }
        for (id, process) in [("reused", reused), ("elsewhere", elsewhere)] {
            #expect(runs(process), "\(id): left alone")
            #expect(said(id).contains("(pid \(process.processIdentifier)) isn't that agent any more"), "\(said(id))")
            #expect(!said(id).contains("ended"), "\(said(id))")
        }
        let check = await VisorServer.oldAgent(pid: elsewhere.processIdentifier, resume: nil, cwd: project.path)
        #expect(check == .notAgent, "a folder never stands for a conversation that isn't there")
        #expect(VisorServer.namesConversation("claude --resume abc") && VisorServer.namesConversation("codex resume abc"))
        #expect(!VisorServer.namesConversation("codex app-server") && !VisorServer.namesConversation("claude -p --append-system-prompt resume it"))
    }

    /// A busy session whose old agent is fake-claude, started fresh in
    /// the session's folder (no conversation in its command line), in a
    /// turn: shown working, its turn's end read from the file fake-claude
    /// writes (stop reasons as Claude Code's), then the agent ended and
    /// the session moved, nothing carried on.
    @Test func aBusyOldAgentFinishesItsTurnThenEnds() async throws {
        let environment = ProcessInfo.processInfo.environment
        let runfiles = try #require(environment["TEST_SRCDIR"], "run under bazel test")
        let fake = runfiles + "/" + (try #require(environment["FAKE_CLAUDE"]))
        let turn = runfiles + "/" + (try #require(environment["FAKE_CLAUDE_TURN"]))
        let home = try folder("home")
        let savedHome = ClaudeSessionFiles.home
        ClaudeSessionFiles.home = home
        let (savedPoll, savedLimit) = (VisorServer.hostPathTurnPoll, VisorServer.hostPathTurnLimit)
        VisorServer.hostPathTurnPoll = .milliseconds(100)
        VisorServer.hostPathTurnLimit = .seconds(60)
        defer {
            ClaudeSessionFiles.home = savedHome
            VisorServer.hostPathTurnPoll = savedPoll
            VisorServer.hostPathTurnLimit = savedLimit
        }

        let project = try folder("busy project")
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: fake)
        agent.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        agent.currentDirectoryURL = project
        var said = environment
        said["CLAUDE_CONFIG_DIR"] = home.appendingPathComponent(".claude").path
        said["FAKE_CLAUDE_RECORDING"] = turn
        // The recorded turn's 3 s, slower, so it's still running when the
        // server comes up.
        said["FAKE_CLAUDE_PACE"] = "3"
        agent.environment = said
        let input = Pipe()
        agent.standardInput = input
        agent.standardOutput = FileHandle.nullDevice
        agent.standardError = FileHandle.nullDevice
        try agent.run()
        defer { if agent.isRunning { agent.terminate() } }
        let prompt: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": "go"]]]]
        try input.fileHandleForWriting.write(contentsOf: try JSONSerialization.data(withJSONObject: prompt) + Data("\n".utf8))
        // Its stdin stays open: it waits for the next prompt after the turn.

        // Its conversation: the file it began, named by its id.
        let projectFiles = home.appendingPathComponent(".claude/projects/" + ClaudeSessionFiles.projectDirectoryName(for: project.path))
        func conversation() -> String? {
            ((try? FileManager.default.contentsOfDirectory(atPath: projectFiles.path)) ?? []).first { $0.hasSuffix(".jsonl") }.map { String($0.dropLast(6)) }
        }
        await until { conversation() != nil }
        let id = try #require(conversation())
        let file = projectFiles.appendingPathComponent(id + ".jsonl")
        #expect(!VisorServer.turnEnded(file, agent: .claude), "in its turn")

        let busy = SessionRecord(info: SessionInfo(id: "busy", agent: .claude, cwd: project.path, title: "Busy", created: 0),
                                 process: IdleProcess(agent: .claude, cwd: project.path, skipPermissions: true, resume: id), entries: [])
        busy.hostPathAgent = (agent.processIdentifier, nil)
        busy.interrupted = true
        let before = VisorServer(port: ServerTestCase.freePort())
        before.sessions = [busy]
        before.saveArchiveNow()
        before.stop()
        let logged = Lines()
        ServerPlatform.current.log = { line in logged.lines.withLock { $0.append(line) } }
        ServerPlatform.current.agentHosts = hosting
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        server.drivenProcess = { _ in WrapperStream() }
        server.nativeWrappers.driverURL = "unix:///tmp/visor-host-path-test.sock"

        await until { server.session("busy")?.info.busy == true }
        #expect(server.session("busy")?.info.busy == true, "shown working while its old agent finishes")
        #expect(server.session("busy")?.notice?.contains("Finishing the turn") == true)
        #expect(agent.isRunning)

        func moved() -> String? { logged.lines.withLock { $0.first { $0.contains("runs under agent-wrapper from now") } } }
        await until(60) { moved() != nil }
        let line = try #require(moved())
        #expect(VisorServer.turnEnded(file, agent: .claude), "its turn ended in its file")
        await until { !agent.isRunning }
        #expect(!agent.isRunning, "then it was ended")
        #expect(line.contains("(pid \(agent.processIdentifier)) ended;") && !line.contains("carrying on"), "\(line)")
        let record = try #require(server.session("busy"))
        #expect(!record.info.busy && record.notice == nil)
        await until { self.hosting.starts.withLock { $0.count } == 1 }
        #expect((record.process as? WrapperStream)?.sent.isEmpty == true, "its turn ended: nothing carried on")
    }

    @Test func aTurnsEndIsReadFromTheAgentsLog() throws {
        let claude = root.appendingPathComponent("claude.jsonl")
        let codex = root.appendingPathComponent("codex.jsonl")
        func write(_ lines: [String], to file: URL) throws { try Data(lines.joined(separator: "\n").utf8).write(to: file) }

        try write([#"{"type":"user","message":{"content":"go"}}"#,
                   #"{"type":"assistant","message":{"stop_reason":"tool_use"}}"#], to: claude)
        #expect(!VisorServer.turnEnded(claude, agent: .claude), "waiting on a tool")
        try write([#"{"type":"user","message":{"content":"go"}}"#,
                   #"{"type":"assistant","message":{"stop_reason":"end_turn"}}"#, #"{"type":"system","subtype":"x"}"#], to: claude)
        #expect(VisorServer.turnEnded(claude, agent: .claude))

        try write([#"{"type":"event_msg","payload":{"type":"task_started"}}"#,
                   #"{"type":"response_item","payload":{"type":"message"}}"#], to: codex)
        #expect(!VisorServer.turnEnded(codex, agent: .codex))
        try write([#"{"type":"event_msg","payload":{"type":"task_started"}}"#,
                   #"{"type":"event_msg","payload":{"type":"task_complete"}}"#], to: codex)
        #expect(VisorServer.turnEnded(codex, agent: .codex))
        #expect(!VisorServer.turnEnded(root.appendingPathComponent("none.jsonl"), agent: .claude))
    }

    @Test func whatTheOldPathLeftInTheAgentsFolderGoes() throws {
        let hosts = AgentChildren.folder
        let files = FileManager.default
        try files.createDirectory(at: hosts.appendingPathComponent("s1"), withIntermediateDirectories: true)
        _ = files.createFile(atPath: hosts.appendingPathComponent("s1/token").path, contents: Data("jwt".utf8))
        try files.createDirectory(at: hosts.appendingPathComponent("s2"), withIntermediateDirectories: true)
        _ = files.createFile(atPath: hosts.appendingPathComponent("s2/token").path, contents: Data("jwt".utf8))
        _ = files.createFile(atPath: hosts.appendingPathComponent("s2/other").path, contents: Data())
        _ = files.createFile(atPath: hosts.appendingPathComponent("abcd1234-9f.sock").path, contents: Data())
        _ = files.createFile(atPath: hosts.appendingPathComponent("driver.sock").path, contents: Data())
        _ = files.createFile(atPath: hosts.appendingPathComponent("hosts.log").path, contents: Data())
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        #expect(!files.fileExists(atPath: hosts.appendingPathComponent("s1").path), "a token's folder, emptied, goes")
        #expect(!files.fileExists(atPath: hosts.appendingPathComponent("s2/token").path))
        #expect(files.fileExists(atPath: hosts.appendingPathComponent("s2/other").path), "anything else stays")
        #expect(!files.fileExists(atPath: hosts.appendingPathComponent("abcd1234-9f.sock").path), "a host's socket goes")
        #expect(files.fileExists(atPath: hosts.appendingPathComponent("driver.sock").path), "the driver's stays")
        #expect(files.fileExists(atPath: hosts.appendingPathComponent("hosts.log").path))
        #expect(VisorServer.isHostSocket("h-0000abcd.sock", placed: true) && !VisorServer.isHostSocket("d.sock", placed: true))
        #expect(!VisorServer.isHostSocket("server.sock", placed: true), "where the binary places them, only the hosts' short names")
    }

    // MARK: Folders from separate volumes, on one

    /// A dial-in session on `cwd`, its conversation `c-<id>`.
    private func dialIn(_ server: VisorServer, _ id: String, cwd: String, runsOn: String = NativeWrappers.runsOn) -> SessionRecord {
        let record = server.takeDriven(SessionInfo(id: id, agent: .claude, cwd: cwd, title: id, created: 0), process: WrapperStream())
        record.move = AgentJobMove(agent: "a-\(id)", session: id, title: id, resume: "c-\(id)", cwd: cwd, runsOn: runsOn)
        return record
    }

    /// Moved from a Mac with separate Visor volumes to one with one: a
    /// session of this computer's whose folder was on the old Sessions or
    /// Sources volume is taken onto the Visor volume's folder, and kept; a
    /// container's keeps the guest's path, one whose folder is here stays,
    /// and one the volume doesn't have either is left as it was.
    @Test func foldersFromSeparateVolumesAreTakenOntoTheVisorVolume() throws {
        let old = root.appendingPathComponent("old-volumes").path
        let volume = root.appendingPathComponent("Visor").path
        func onVolume(_ path: String) -> String? { path.hasPrefix(old + "/") ? volume + path.dropFirst(old.count) : nil }
        for made in ["Sessions/Claude/native", "Sources/project", "Sessions/Claude/boxed"] {
            try FileManager.default.createDirectory(atPath: volume + "/" + made, withIntermediateDirectories: true)
        }
        let here = try folder("here")
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        let native = dialIn(server, "native", cwd: old + "/Sessions/Claude/native")
        let project = SessionRecord(info: SessionInfo(id: "project", agent: .claude, cwd: old + "/Sources/project", title: "project", created: 0),
                                    process: WrapperStream())
        server.sessions.append(project)
        let boxed = dialIn(server, "boxed", cwd: old + "/Sessions/Claude/boxed", runsOn: PlacedContainer.sessions.rawValue)
        let staying = dialIn(server, "staying", cwd: here.path)
        let gone = dialIn(server, "gone", cwd: old + "/Sessions/Claude/gone")

        let moved = server.takeFoldersOntoVolume(onVolume)
        #expect(Set(moved) == ["native", "project"])
        #expect(native.info.cwd == volume + "/Sessions/Claude/native" && native.move?.cwd == native.info.cwd, "its move's folder with it")
        #expect(native.info.resumeCommand?.contains(volume + "/Sessions/Claude/native") == true, "\(native.info.resumeCommand ?? "none")")
        #expect(project.info.cwd == volume + "/Sources/project")
        #expect(boxed.info.cwd == old + "/Sessions/Claude/boxed", "a container's keeps the guest's path")
        #expect(staying.info.cwd == here.path)
        #expect(gone.info.cwd == old + "/Sessions/Claude/gone", "nowhere better to go")

        // Kept: read back by the next server.
        server.stop()
        let again = VisorServer(port: ServerTestCase.freePort())
        defer { again.stop() }
        #expect(again.session("native")?.info.cwd == volume + "/Sessions/Claude/native")
        #expect(again.session("native")?.move?.cwd == volume + "/Sessions/Claude/native")
    }

    /// A native session whose folder isn't there (and can't be made) isn't
    /// spawned: it says its folder is missing, never that agent-wrapper is.
    @Test func aNativeAgentWithoutItsFolderSaysItsFolderIsMissing() throws {
        let file = root.appendingPathComponent("a-file")
        _ = FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))
        let missing = file.appendingPathComponent("Claude/s-missing").path
        let logged = Lines()
        ServerPlatform.current.log = { line in logged.lines.withLock { $0.append(line) } }
        ServerPlatform.current.agentHosts = hosting
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        server.drivenProcess = { _ in WrapperStream() }
        server.nativeWrappers.driverURL = "unix:///tmp/visor-host-path-test.sock"
        let record = dialIn(server, "s-missing", cwd: missing)
        #expect(!server.startNativeWrapper(record))
        #expect(hosting.starts.withLock { $0.isEmpty }, "nothing spawned")
        #expect(record.info.agentState == .stopped)
        let said = logged.lines.withLock { $0 }.joined(separator: "\n")
        #expect(said.contains("its folder \(missing) isn't on this computer"), "\(said)")
        #expect(!said.contains("No such file or directory"))
    }

    // MARK: Who a native session commits as

    /// The agents file names the bot (its git identity, and a credential
    /// helper in GIT_CONFIG_*): a session's agent gets all of it by default;
    /// one acting as the owner gets none of git's settings, and the rest of
    /// the file all the same. Set by REST, kept, and told to clients.
    @Test func aSessionActingAsTheOwnerTakesNoneOfTheAgentsFilesGitSettings() throws {
        let saved = ServerPlatform.current.host
        defer { ServerPlatform.current.host = saved }
        ServerPlatform.current.host.dataDirectory = root
        let agents = root.appendingPathComponent("agents", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try ("GIT_AUTHOR_NAME=the-app[bot]\nGIT_COMMITTER_EMAIL=1+the-app[bot]@users.noreply.github.com\nGIT_CONFIG_COUNT=1\n"
             + "GIT_CONFIG_KEY_0=credential.helper\nGIT_CONFIG_VALUE_0=!/bin/agent-token credential claude\nGH_TOKEN=not-this\nEXTRA=kept\n")
            .write(to: agents.appendingPathComponent("claude.env"), atomically: true, encoding: .utf8)
        ServerPlatform.current.agentHosts = hosting
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        server.drivenProcess = { _ in WrapperStream() }
        server.nativeWrappers.driverURL = "unix:///tmp/visor-host-path-test.sock"
        let bot = dialIn(server, "as-bot", cwd: try folder("as-bot").path)
        let owner = dialIn(server, "as-owner", cwd: try folder("as-owner").path)
        let call = VisorServer.RESTCall(request: HTTPRequest(method: "POST", path: "/api/sessions/as-owner/git-identity", headers: [:], body: ""),
                                        parts: ["sessions", "as-owner", "git-identity"], query: [:], body: {
                                            var e = Envelope(type: "git-identity"); e.text = "owner"; return e }())
        #expect(server.restSetGitIdentity(call).status == 200)
        #expect(owner.info.actsAsOwner == true && bot.info.actsAsOwner == nil)

        #expect(server.startNativeWrapper(bot) && server.startNativeWrapper(owner))
        let starts = hosting.starts.withLock { $0 }
        let botEnvironment = try #require(starts.first { $0.environment["VISOR_SESSION"] == "as-bot" }?.environment)
        let ownerEnvironment = try #require(starts.first { $0.environment["VISOR_SESSION"] == "as-owner" }?.environment)
        #expect(botEnvironment["GIT_AUTHOR_NAME"] == "the-app[bot]" && botEnvironment["GIT_CONFIG_VALUE_0"] != nil, "the bot's, by default")
        #expect(!ownerEnvironment.keys.contains { $0.hasPrefix("GIT_AUTHOR_") || $0.hasPrefix("GIT_COMMITTER_") || $0.hasPrefix("GIT_CONFIG_") },
                "none of git's: \(ownerEnvironment.keys.filter { $0.hasPrefix("GIT") }.sorted())")
        #expect(ownerEnvironment["GH_TOKEN"] == nil, "gh's own sign-in, not the file's token")
        #expect(ownerEnvironment["EXTRA"] == "kept" && botEnvironment["EXTRA"] == "kept", "the rest of the file all the same")

        // Kept: read back by the next server.
        server.stop()
        let again = VisorServer(port: ServerTestCase.freePort())
        defer { again.stop() }
        #expect(again.session("as-owner")?.info.actsAsOwner == true)
        #expect(again.session("as-bot")?.info.actsAsOwner == nil)
    }
}
}

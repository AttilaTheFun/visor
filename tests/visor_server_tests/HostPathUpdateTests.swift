// The update from a build that still ran agents on the old host path
// (VisorServer+HostPathUpdate): a session written down with such an agent
// (its `agentPID`, its `host`) has that agent ended once, then its agent
// started under agent-wrapper on its conversation; one whose turn was cut
// short carries it on. Then the pid and the host are cleared. And what the
// old path left in the agents' folder goes.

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
}
}

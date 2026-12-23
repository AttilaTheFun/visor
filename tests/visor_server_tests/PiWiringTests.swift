// pi's wiring in the server: pi is one of the kinds whose agent dials in
// under agent-wrapper (VisorServer+NativeDialIn), and the wrapper is told
// its harness is pi and where pi is; a kind agent-wrapper cannot run is
// refused; pi's model list is what pi answered, and nothing else; and a
// pi session's model change is sent down live while its effort — a launch
// option — restarts its agent (VisorServer+Messages.performSettings).

import Foundation
import Synchronization
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

/// Starts nothing: each wrapper's start written down, every one running
/// until the test ends.
private final class PiHosting: AgentHosting {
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

/// The tools the server finds: a pi in the test's own bin folder alone.
private struct PiTools: ToolLocating {
    let directories: [String]

    func searchPath(_ environment: [String: String]) -> [String] { [] }
    func fileNames(for tool: String) -> [String] { [tool] }
    func ask(for tool: String) async -> String? { nil }
    func environment(_ base: [String: String]) -> [String: String] { base }
    func searchPath(_ directory: String, before environment: [String: String]) -> [String: String] { environment }
    func command(_ executable: String, _ arguments: [String]) -> ShellCommand { ShellCommand(executable, arguments) }
}

/// A pi session's agent as the server holds it under agent-wrapper: what
/// it was asked, and whether it was stopped.
@MainActor
private final class PiAgent: HandingBackProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = true
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }
    var takesHandBack: Bool { false }
    var takesModelLive = true
    private(set) var stopped = false
    private(set) var changes: [(model: String?, effort: String?)] = []

    init(model: String? = nil, effort: String? = nil) {
        self.model = model
        self.effort = effort
        (events, _) = AsyncStream.makeStream()
    }

    func send(_ text: String) throws {}
    func start() throws {}
    func interrupt() {}
    func stop() { stopped = true }
    func end(within deadline: Duration) async {}
    func handBack() {}
    func changeModel(_ model: String?, effort: String?) { changes.append((model, effort)) }
    func setMemoryLimit(_ bytes: UInt64) {}
}

extension ServerTests {
@Suite @MainActor final class PiWiringTests {
    private var server: VisorServer!
    private var root: URL!
    private var hosting: PiHosting!
    private var piPath: String!
    private var platform: ServerPlatform!

    init() throws {
        TestPlatform.install()
        platform = ServerPlatform.current
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-pi-wiring-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: ServerTestCase.freePort())
        // agent-wrapper beside the "host" program, as in the app's Helpers.
        let helpers = root.appendingPathComponent("Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let wrapper = helpers.appendingPathComponent("agent-wrapper")
        _ = FileManager.default.createFile(atPath: wrapper.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        hosting = PiHosting(program: helpers.appendingPathComponent("visor-agent-host").path)
        // pi, where the server looks for its tools.
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let pi = bin.appendingPathComponent("pi")
        _ = FileManager.default.createFile(atPath: pi.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        piPath = pi.path
        var installed = platform!
        installed.agentHosts = hosting
        installed.tools = PiTools(directories: [bin.path])
        ServerPlatform.current = installed
        server.drivenProcess = { _ in PiAgent() }
        server.nativeWrappers.driverURL = "unix:///tmp/pi-wiring-test.sock"
    }

    isolated deinit {
        server.stop()
        hosting.over.withLock { $0 = true }
        ServerPlatform.current = platform
        try? FileManager.default.removeItem(at: root)
    }

    /// An idle pi session as a new one is: an IdleProcess until its wrapper
    /// dials in.
    private func idlePi(_ id: String, model: String? = nil, effort: String? = nil, busy: Bool = false) -> SessionRecord {
        let info = SessionInfo(id: id, agent: .pi, cwd: "/tmp", title: "pi", busy: busy, model: model, effort: effort, created: 0)
        let record = SessionRecord(info: info, process: server.makeProcess(info, resume: nil), entries: [])
        server.sessions.append(record)
        return record
    }

    /// A pi session whose agent is under agent-wrapper already, its move
    /// naming `agent`: what a settings change finds.
    private func dialledIn(_ id: String, agent: PiAgent, model: String = "", effort: String = "") -> SessionRecord {
        let info = SessionInfo(id: id, agent: .pi, cwd: "/tmp", title: "pi", model: model.isEmpty ? nil : model,
                               effort: effort.isEmpty ? nil : effort, created: 0)
        let record = SessionRecord(info: info, process: agent, entries: [])
        record.driven = true
        record.move = AgentJobMove(agent: "old-agent", session: id, title: "pi", model: model, effort: effort, resume: "c-1", cwd: "/tmp",
                                   runsOn: NativeWrappers.runsOn)
        server.sessions.append(record)
        return record
    }

    /// The job the wrapper was given, as JSON.
    private static func job(_ start: WrapperStart) -> [String: Any]? {
        guard let json = start.environment["AGENT_JOB"], let data = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// pi is one of the kinds that dials in (NativeDialIn.swift's guard),
    /// and the wrapper is told pi's harness and where pi is.
    @Test func testPiStartsDialledInWithItsOwnHarnessAndProgram() throws {
        let record = idlePi("pi-start", model: "openrouter/deepseek-v4.1-flash-1017")
        #expect(server.startsNativeAgent(record), "pi is a kind that dials in")
        #expect(record.driven && server.isDialIn(record))
        #expect(hosting.starts.withLock { $0.count } == 1, "its wrapper started")
        let start = try #require(hosting.starts.withLock { $0.first })
        #expect(start.environment["AGENT_WRAPPER_PI"] == piPath, "the wrapper is told where pi is")
        #expect(start.environment["AGENT_WRAPPER_CLAUDE"] == nil, "and not where Claude is")
        let job = try #require(Self.job(start))
        #expect(job["harness"] as? String == "pi", "agent-wrapper's harness vocabulary")
        #expect(job["agent"] as? String == record.move?.agent)
        #expect(job["model"] as? String == "openrouter/deepseek-v4.1-flash-1017")
        #expect(job["effort"] == nil, "no effort chosen: none passed")
        #expect(job["driverURL"] as? String == server.nativeWrappers.driverURL)
        #expect(record.process is PiAgent, "the session is run by the wrapper's agent from now")
    }

    /// A kind agent-wrapper cannot run is refused, and nothing is started
    /// or taken over.
    @Test func testAHarnessThatIsNotClaudeCodexOrPiIsRefused() throws {
        let info = SessionInfo(id: "gone", agent: .unavailable, cwd: "/tmp", title: "Gone", created: 0)
        let record = SessionRecord(info: info, process: server.makeProcess(info, resume: nil), entries: [])
        server.sessions.append(record)
        #expect(!server.startsNativeAgent(record), "not a harness agent-wrapper runs")
        #expect(!record.driven && record.move == nil, "left as it was")
        #expect(hosting.starts.withLock { $0.isEmpty }, "nothing started")
    }

    /// pi's list is what pi answered `get_available_models`: each model as
    /// `provider/id`, its name without pi's pricing and speed tail, the
    /// thinking levels its map takes (a null one is not a level), and none
    /// until pi has answered at all.
    @Test func testPisModelListIsWhatPiAnswered() throws {
        let line = #"{"type":"response","command":"get_available_models","success":true,"data":{"models":[{"id":"deepseek-v4.1-flash-1017","provider":"openrouter","name":"DeepSeek V4.1 Flash 1017 — $0.30 / $1.20 · 1.05M ctx · 133 tps","thinkingLevelMap":{"low":"low","high":"high","max":null}},{"id":"solo","name":"Solo"}]}}"#
        let listed = try #require(PiHarness.models(inLine: line), "the answer, read")
        #expect(listed.models.map(\.id) == ["openrouter/deepseek-v4.1-flash-1017", "solo"], "provider/id, as --model takes it")
        let deepseek = try #require(listed.models.first)
        #expect(deepseek.title == "DeepSeek V4.1 Flash 1017", "the name, not pi's tail")
        #expect(deepseek.subtitle == "$0.30 / $1.20 · 1.05M ctx · 133 tps")
        #expect(deepseek.efforts == ["low", "high"], "the levels its map takes, none it nulls")
        #expect(deepseek.group == "openrouter")
        #expect(listed.models[1].group == nil, "no provider: no group")
        #expect(listed.models[1].efforts.isEmpty, "no map: no level marked")
        #expect(listed.models.map(\.listed) == [true, true], "pi lists all it offers")
        #expect(PiHarness.models(inLine: #"{"type":"response","command":"get_available_thinking_levels","success":true,"data":{}}"#) == nil,
                "another answer is not the model list")
        #expect(AgentHarnesses.standard.harness(for: .pi) as? PiHarness != nil, "pi is one of the harnesses Visor ships")

        // Nothing until pi answers; then exactly what it said.
        let saved = PiHarness.asked.withLock { $0 }
        PiHarness.asked.withLock { $0 = nil }
        defer { PiHarness.asked.withLock { $0 = saved } }
        #expect(PiHarness().catalog().models.isEmpty, "none until it has answered")
        PiHarness.asked.withLock { $0 = listed }
        let catalog = PiHarness().catalog()
        #expect(catalog.models == listed.models)
        #expect(catalog.model(matching: "openrouter/deepseek-v4.1-flash-1017")?.title == "DeepSeek V4.1 Flash 1017")
        #expect(catalog.model(matching: "openrouter/no-longer-listed") == nil, "a model pi does not list is not one of its own")
    }

    /// A pi model change goes down to the wrapper live (protocol 3): the
    /// same agent carries on, and its next start is on the new model too.
    @Test func testAPiModelChangeGoesDownLiveWithNoRestart() throws {
        let agent = PiAgent(model: "openrouter/old-model", effort: "low")
        let record = dialledIn("pi-model", agent: agent, model: "openrouter/old-model", effort: "low")
        server.perform(.settings(session: "pi-model", model: "openrouter/new-model", effort: nil), from: nil)
        #expect(agent.changes.count == 1, "sent down, not a restart")
        #expect(agent.changes.first?.model == "openrouter/new-model")
        #expect(!agent.stopped, "the same agent carries on")
        #expect(hosting.starts.withLock { $0.isEmpty }, "no wrapper started: no restart")
        #expect(record.move?.agent == "old-agent", "the agent it runs is the one it ran")
        #expect(record.info.model == "openrouter/new-model")
        #expect(record.move?.model == "openrouter/new-model", "a later agent starts on it")
        #expect(!record.restartWhenIdle)
    }

    /// pi's effort is a launch option, so a change of it restarts the
    /// agent: the old one stopped, a new one started on the new level, and
    /// nothing sent down live.
    @Test func testAPiEffortChangeRestartsTheAgent() throws {
        let agent = PiAgent(model: "openrouter/model", effort: "low")
        let record = dialledIn("pi-effort", agent: agent, model: "openrouter/model", effort: "low")
        server.perform(.settings(session: "pi-effort", model: nil, effort: "high"), from: nil)
        #expect(agent.stopped, "the agent it ran ended")
        #expect(agent.changes.isEmpty, "an effort is never sent down live")
        let start = try #require(hosting.starts.withLock { $0.first }, "a new agent started")
        let job = try #require(Self.job(start))
        #expect(job["effort"] as? String == "high", "on the new effort")
        #expect(job["model"] as? String == "openrouter/model", "the model it had")
        #expect(record.move?.agent != "old-agent", "a new agent")
        #expect(record.move?.effort == "high")
        #expect(record.info.effort == "high")
        #expect(hosting.starts.withLock { $0.count } == 1)
    }

    /// A pi effort change mid-turn waits: the turn is not cut short, the
    /// restart is what happens when the agent next falls idle.
    @Test func testAPiEffortChangeWhileBusyRestartsWhenIdle() {
        let agent = PiAgent(effort: "low")
        let record = dialledIn("pi-busy", agent: agent, effort: "low")
        record.info.busy = true
        server.perform(.settings(session: "pi-busy", model: nil, effort: "high"), from: nil)
        #expect(record.restartWhenIdle, "the restart waits for the turn")
        #expect(agent.changes.isEmpty, "not taken live")
        #expect(!agent.stopped, "not stopped mid-turn")
        #expect(hosting.starts.withLock { $0.isEmpty }, "no agent started yet")
        #expect(record.info.effort == "high")
    }

    /// pi's approval gate is a launch flag too (VISOR_APPROVALS, set at
    /// launch unless the session skips permissions), so changing the
    /// session's approvals restarts its agent as Claude's does — not sent
    /// down live; and while busy, when idle.
    @Test func testAPiPermissionsChangeRestartsTheAgent() throws {
        let agent = PiAgent(model: "openrouter/model", effort: "low")
        let record = dialledIn("pi-permissions", agent: agent, model: "openrouter/model", effort: "low")
        var manual = Envelope(type: "permissions")
        manual.session = "pi-permissions"
        manual.skipPermissions = false
        server.perform(manual, from: nil)
        #expect(agent.stopped, "the agent it ran ended")
        #expect(record.info.skipPermissions == false)
        let start = try #require(hosting.starts.withLock { $0.first }, "a new agent started")
        let job = try #require(Self.job(start))
        #expect(job["skipPermissions"] as? Bool == false, "the new agent asks")
        #expect(record.move?.agent != "old-agent", "a new agent")
        #expect(hosting.starts.withLock { $0.count } == 1)
    }

    @Test func testAPiPermissionsChangeWhileBusyRestartsWhenIdle() {
        let agent = PiAgent(effort: "low")
        let record = dialledIn("pi-permissions-busy", agent: agent, effort: "low")
        record.info.busy = true
        var manual = Envelope(type: "permissions")
        manual.session = "pi-permissions-busy"
        manual.skipPermissions = false
        server.perform(manual, from: nil)
        #expect(record.restartWhenIdle, "the restart waits for the turn")
        #expect(!agent.stopped, "not stopped mid-turn")
        #expect(hosting.starts.withLock { $0.isEmpty }, "no agent started yet")
        #expect(record.info.skipPermissions == false)
    }
}
}

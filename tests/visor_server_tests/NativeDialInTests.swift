// Native sessions whose agents dial in (ServerSettings.nativeAgentsDialIn,
// VisorServer+NativeDialIn): the setting and its override, the wrappers'
// tokens as the driver asks of them (NativeWrappers), and a dial-in
// session's place (this computer's, never moved back). The agent-wrapper
// itself, dialling the driver through a restart, is the end-to-end test's
// (//tests/visor_e2e_tests).

import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

/// A dial-in session's process as the server holds it (VisorDriver's
/// DrivenProcess in the app).
@MainActor
private final class WrapperStream: AgentProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = true
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }

    init() { (events, _) = AsyncStream.makeStream() }

    func send(_ text: String) throws {}
    func start() throws {}
    func interrupt() {}
    func stop() {}
    func end(within deadline: Duration) async {}
}

extension ServerTests {
@Suite @MainActor final class NativeDialInTests {
    private var server: VisorServer!
    private var root: URL!

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-native-dial-in-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: 7995)
    }

    isolated deinit {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    @Test func theSettingIsOnUnlessSetOffAndTheEnvironmentOverridesIt() throws {
        var settings = ServerSettings()
        #expect(settings.nativeAgentsDialIn, "on by default (0.75: every session through a wrapper)")
        #expect(VisorServer.nativeAgentsDialIn(settings, environment: [:]))
        #expect(!VisorServer.nativeAgentsDialIn(settings, environment: ["VISOR_NATIVE_AGENTS_DIAL_IN": "0"]))
        settings.nativeAgentsDialIn = false
        #expect(VisorServer.nativeAgentsDialIn(settings, environment: ["VISOR_NATIVE_AGENTS_DIAL_IN": "1"]))
        #expect(VisorServer.dialInSet(in: [:]) == nil)
        let kept = try JSONDecoder().decode(ServerSettings.self, from: JSONEncoder().encode(settings))
        #expect(!kept.nativeAgentsDialIn, "turned off, kept so in settings.json")
        let before = try JSONDecoder().decode(ServerSettings.self, from: Data("{}".utf8))
        #expect(before.nativeAgentsDialIn, "a file that doesn't say (one from before, or never turned off) reads as on")
        let on = String(decoding: try JSONEncoder().encode(ServerSettings()), as: UTF8.self)
        #expect(!on.contains("nativeAgentsDialIn"), "on is the default, not written")
    }

    @Test func aWrapperIsLetInWithItsOwnTokenAlone() {
        let wrappers = server.nativeWrappers
        let session = server.takeDriven(SessionInfo(id: "s-native", agent: .claude, cwd: "/tmp", title: "Native", created: 0),
                                        process: WrapperStream())
        session.move = AgentJobMove(agent: "A-1", session: "s-native", title: "Native", resume: "", cwd: "/tmp", runsOn: NativeWrappers.runsOn)
        #expect(wrappers.access("a-1", bearers: ["x"], withinGrace: false, now: Date()) == .unknown, "not placed: unknown")
        wrappers.place("A-1", session: "s-native")
        let token = wrappers.token(for: "a-1")
        #expect(wrappers.access("a-1", bearers: [token], withinGrace: false, now: Date()) == .granted)
        #expect(wrappers.access("A-1", bearers: [], withinGrace: false, now: Date()) != .granted, "no token, no entry")
        wrappers.place("a-2", session: "s-native")
        #expect(wrappers.access("a-2", bearers: [token], withinGrace: false, now: Date()) != .granted, "another agent's token")
        #expect(wrappers.session(of: "a-1") == "s-native")
        #expect(wrappers.conversation(of: "a-1") == nil, "its conversation is on this computer already")
        #expect(!wrappers.runsInContainer("a-1"), "its session gets this computer's MCP servers")
        #expect(wrappers.runs(session: "s-native"))
        wrappers.release(session: "s-native", after: .seconds(60))
        #expect(!wrappers.runs(session: "s-native"), "let go")
    }

    @Test func aDialInSessionIsThisComputersAndIsNeverMovedBack() {
        let record = server.takeDriven(SessionInfo(id: "s-here", agent: .claude, cwd: "/tmp", title: "Here", created: 0),
                                       process: WrapperStream())
        record.move = AgentJobMove(agent: "a-3", session: "s-here", title: "Here", resume: "c-1", cwd: "/tmp", runsOn: NativeWrappers.runsOn)
        #expect(server.isDialIn(record))
        #expect(record.info.placement == .host, "on this computer, as a host session is")
        guard case .failure(let refusal) = server.moveBack("s-here", resume: "c-1", cwd: "", why: "test") else {
            Issue.record("a dial-in session isn't moved back")
            return
        }
        #expect(refusal.reason.contains("runs on this computer already"))
        #expect(server.nativeConversation(of: record) == "c-1", "carries on the conversation it began with")
        record.move?.conversation = "c-2"
        #expect(server.nativeConversation(of: record) == "c-2", "then the one its wrapper said")
    }

    @Test func withNoDriverANativeSessionKeepsTheHostPath() {
        server.settings.nativeAgentsDialIn = true
        #expect(!server.dialsInNatively, "no driver serves this server, so nothing dials in")
    }
}
}

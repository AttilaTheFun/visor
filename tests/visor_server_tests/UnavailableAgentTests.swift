// An agent Visor no longer offers (OpenRouter's, removed): a session kept
// under it still loads, as an agent no longer available, and nothing
// starts it; a name this build does not know decodes the same way, never
// failing the store or starting another agent on its conversation.

import Foundation
import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class UnavailableAgentTests {
    private var root: URL!

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-unavailable-agent-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
    }

    /// The stored and the wire kinds: a retired or unknown name is
    /// unavailable, "ori" is still Claude's, and neither is offered.
    @Test func testAnUnknownAgentDecodesAsUnavailable() throws {
        for name in ["openrouter", "something-new"] {
            let info = try JSONDecoder().decode(SessionInfo.self, from: Data(#"{"id":"S","agent":"\#(name)","cwd":"/tmp","title":"Old"}"#.utf8))
            #expect(info.agent == .unavailable, "\(name)")
            #expect(!info.agent.startable)
        }
        let ori = try JSONDecoder().decode(SessionInfo.self, from: Data(#"{"id":"S","agent":"ori"}"#.utf8))
        #expect(ori.agent == .claude)
        #expect(AgentKind(wire: "openrouter") == .unavailable)
        #expect(AgentKind.allCases == [.claude, .codex, .antigravity])
        // Off the wire: the session is listed, the retired agent's catalog is not.
        let welcome = """
            {"type":"welcome","host":"Mac","sessions":[{"id":"O","agent":"openrouter","cwd":"/tmp","title":"Old"}],\
            "catalogs":[{"agent":"claude","models":[]},{"agent":"openrouter","models":[]}]}
            """
        let decoded = try #require(Envelope.decode(welcome))
        #expect((decoded.sessions?.map(\.agent)) == [.unavailable])
        #expect((decoded.catalogs?.map(\.agent)) == [.claude])
    }

    /// An agent is offered for a new session only where it's installed; all
    /// of them until the computer has said.
    @Test func testOnlyInstalledAgentsAreOffered() {
        let codex = AgentCatalog(agent: .codex, models: [])
        #expect(AgentCatalog.installed(in: []) == [.claude, .codex])
        #expect(AgentCatalog.installed(in: [codex, AgentCatalog(agent: .claude, models: [])]) == [.claude, .codex])
        #expect(AgentCatalog.installed(in: [codex, AgentCatalog(agent: .claude, models: [], available: false)]) == [.codex])
        #expect(AgentCatalog.installed(in: [AgentCatalog(agent: .codex, models: [], available: false)]).isEmpty)
    }

    /// One kept by an older server loads with its transcript, beside the
    /// chats, and a message to it starts nothing and says why.
    @Test func testAStoredOpenRouterSessionLoadsAndCannotBeStarted() throws {
        let file = """
            [{"info":{"id":"O","agent":"openrouter","cwd":"/tmp","title":"OpenRouter 1","created":1},"resumeID":"r1",\
            "entries":[{"id":"u1","role":"user","text":"Hello"}]},
             {"info":{"id":"C","agent":"claude","cwd":"/tmp","title":"Chat","created":2},"entries":[]}]
            """
        try Data(file.utf8).write(to: root.appendingPathComponent("sessions.json"))
        let server = VisorServer(port: 7994)
        defer { server.stop() }
        #expect(server.storeIsReadable)
        #expect(server.sessions.map(\.info.id) == ["O", "C"])
        let old = try #require(server.session("O"))
        #expect(old.info.agent == .unavailable)
        #expect(old.info.title == "OpenRouter 1")
        #expect(old.entries.map(\.text) == ["Hello"])
        #expect(old.process is UnavailableAgentProcess)
        server.deliver("Carry on", to: old)
        #expect(old.error?.contains("no longer available") == true)
        #expect(!old.info.busy)
    }

    /// Nor is a new one started under it.
    @Test func testANewSessionOfAnUnavailableAgentIsRefused() throws {
        let server = VisorServer(port: 7994)
        defer { server.stop() }
        let start = try #require(Envelope.decode(#"{"type":"start","id":"N","agent":"openrouter","cwd":"/tmp","title":""}"#))
        server.perform(start, from: nil)
        #expect(server.session("N") == nil)
    }
}
}

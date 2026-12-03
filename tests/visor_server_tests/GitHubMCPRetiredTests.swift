// gh_mcp retired: a server started on settings that still send sessions to
// a gh MCP (an `mcpEndpoints` entry named gh, agent-proxy's upstream gh on
// 7470, `agentProxy.gh`) takes them out of settings.json before anything
// reads them, and keeps everything else as it was; settings with none are
// left untouched.

import Foundation
@testable import VisorServer
import Testing

extension ServerTests {
@Suite(.serialized) @MainActor final class GitHubMCPRetiredTests {
    private var root: URL!

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-gh-retired-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func settingsAsTheMiniHasThem() -> ServerSettings {
        var settings = ServerSettings()
        settings.mcpEndpoints = [MCPEndpoint(name: "gh", url: "http://127.0.0.1:7439/mcp/gh"),
                                 MCPEndpoint(name: "nimbus", url: "http://127.0.0.1:7439/mcp/nimbus")]
        settings.agentProxy = AgentProxySettings(
            mcp: .init(upstreams: [.init(name: "gh", url: "http://127.0.0.1:7470/mcp"), .init(name: "nimbus", url: "http://127.0.0.1:7445/mcp")]),
            relayPort: 7438, gh: .init())
        settings.sshEnabled = false
        // An id already, so the start has nothing else to write.
        settings.serverID = "server-id-for-the-test"
        return settings
    }

    @Test func aServersStartTakesTheGitHubMCPOutOfItsSettings() throws {
        settingsAsTheMiniHasThem().keep(at: VisorServer.settingsURL)
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        let kept = ServerSettings.kept(at: VisorServer.settingsURL)
        for settings in [server.settings, kept] {
            #expect(settings.mcpEndpoints.map(\.name) == ["nimbus"], "the gh endpoint gone, nimbus kept")
            #expect(settings.agentProxy?.mcp?.upstreams.map(\.name) == ["nimbus"], "agent-proxy's gh upstream gone")
            #expect(settings.agentProxy?.gh == nil, "gh_mcp in agent-proxy gone")
            #expect(settings.agentProxy?.relayPort == 7438, "the relay, the containers' way to GitHub, kept")
            #expect(settings.sshEnabled == false, "the rest as it was")
        }
    }

    @Test func settingsWithoutItAreLeftAlone() throws {
        var settings = settingsAsTheMiniHasThem()
        #expect(settings.retireGitHubMCP().count == 3)
        settings.keep(at: VisorServer.settingsURL)
        let before = try Data(contentsOf: VisorServer.settingsURL)
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        #expect(try Data(contentsOf: VisorServer.settingsURL) == before, "not written")
        #expect(settings.retireGitHubMCP().isEmpty, "nothing left to take out")
    }
}
}

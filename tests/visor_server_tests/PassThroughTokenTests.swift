// A native session's MCP endpoint at this computer's own pass-through is
// refused unless its secret X-Visor-Proxy is agent-proxy's mcp/token: when
// either is missing, or they differ, `GET /api/mcp` says so on the endpoint
// (`problem`), never with either value; an endpoint elsewhere, or one whose
// token is the pass-through's, has none.

import Foundation
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

extension ServerTests {
@Suite @MainActor final class PassThroughTokenTests {
    private var server: VisorServer!

    init() {
        TestPlatform.install()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-pass-through-token-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: ServerTestCase.freePort())
        var proxy = server.settings.agentProxy ?? AgentProxySettings()
        proxy.mcp = AgentProxySettings.MCP(port: 7439)
        server.settings.agentProxy = proxy
    }

    isolated deinit { server.stop() }

    private func endpoint(_ url: String = "http://127.0.0.1:7439/mcp/nimbus", token: String?) -> MCPEndpoint {
        if let token { VisorServer.secrets.set(MCPEndpoint.secretKey(endpoint: "nimbus", header: "X-Visor-Proxy"), token) }
        return MCPEndpoint(name: "nimbus", url: url, headers: [MCPEndpoint.Header(name: "X-Visor-Proxy", secret: true)])
    }

    private func setPassThroughToken(_ token: String?) {
        VisorServer.secrets.set(AgentProxySettings.secretKey(AgentProxySettings.mcpTokenName), token)
    }

    @Test func aMissingOrDifferentTokenIsSaidAndAMatchingOneIsnt() throws {
        setPassThroughToken(nil)
        let noToken = try #require(server.passThroughTokenProblem(endpoint(token: "tok-ALPHA-7f3")))
        #expect(noToken.contains("agent-proxy has no sessions' token"))

        setPassThroughToken("tok-ALPHA-7f3")
        #expect(server.passThroughTokenProblem(endpoint(token: "tok-ALPHA-7f3")) == nil, "the same: served")

        VisorServer.secrets.set(MCPEndpoint.secretKey(endpoint: "nimbus", header: "X-Visor-Proxy"), nil)
        let unkept = try #require(server.passThroughTokenProblem(endpoint(token: nil)))
        #expect(unkept.contains("has no value kept"))

        let different = try #require(server.passThroughTokenProblem(endpoint(token: "tok-BRAVO-9c1")))
        #expect(different.contains("isn't agent-proxy's mcp/token"))
        #expect(!different.contains("tok-ALPHA") && !different.contains("tok-BRAVO"), "never a value")

        let shown = MCPEndpoint(name: "nimbus", url: "http://127.0.0.1:7439/mcp/nimbus")
        #expect(server.passThroughTokenProblem(shown)?.contains("shows no X-Visor-Proxy") == true)

        #expect(server.passThroughTokenProblem(endpoint("http://127.0.0.1:7470/mcp", token: "other")) == nil, "not at the pass-through")
        #expect(server.passThroughTokenProblem(endpoint("https://nimbus.example/mcp", token: "other")) == nil)
    }

    @Test func getMCPSaysTheProblemOnItsEndpoint() throws {
        setPassThroughToken("tok-ALPHA-7f3")
        server.settings.mcpEndpoints = [endpoint(token: "tok-BRAVO-9c1")]
        let call = VisorServer.RESTCall(request: HTTPRequest(method: "GET", path: "/api/mcp", headers: [:], body: ""),
                                        parts: ["mcp"], query: [:], body: Envelope(type: "mcp"))
        let body = try #require(parseJSON(server.restMCP(call).body))
        let said = try #require(body["endpoints"].array?.first?["problem"].string)
        #expect(said.contains("isn't agent-proxy's mcp/token"))
        #expect(!body.encoded().contains("tok-ALPHA") && !body.encoded().contains("tok-BRAVO"), "no value in the answer")
    }
}
}

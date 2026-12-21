// A native session's MCP endpoint at this computer's own pass-through
// (agent-proxy's loopback MCP, `agentProxy.mcp.port`) is served only when it
// shows the pass-through's sessions' token: its secret `X-Visor-Proxy` the
// same as agent-proxy's `mcp/token`. When either is missing, or the two
// differ, every native session's call to it is refused, and its agents just
// lack its tools. That is said plainly instead: on the endpoint in `GET
// /api/mcp` (`problem`), in Settings' Proxy & MCP Servers, and in the
// server's log at its start and when the endpoints change. The values are
// compared here alone, never shown or sent.

import Foundation
import VisorProtocol

extension VisorServer {
    /// Why `endpoint` would be refused by this computer's pass-through, or
    /// nil: it isn't at the pass-through, or its token is the pass-through's.
    func passThroughTokenProblem(_ endpoint: MCPEndpoint) -> String? {
        guard let port = settings.agentProxy?.mcp?.port, let url = URL(string: endpoint.url), let host = url.host,
              ["127.0.0.1", "localhost", "::1"].contains(host), url.port == port else { return nil }
        let header = NativeMCPProxyHeader.token
        let fix = "Set agent-proxy's mcp/token (Visor agent-proxy secret-set mcp/token) and the same value as \(endpoint.name)'s secret \(header) (PUT /api/mcp)."
        let token = Self.secrets.get(AgentProxySettings.secretKey(AgentProxySettings.mcpTokenName)) ?? ""
        guard let shown = endpoint.headers.first(where: { $0.name.caseInsensitiveCompare(header) == .orderedSame }) else {
            return "\(endpoint.name) shows no \(header): agent-proxy's pass-through refuses this computer's sessions' calls to it. " + fix
        }
        let value = shown.secret ? (Self.secrets.get(MCPEndpoint.secretKey(endpoint: endpoint.name, header: shown.name)) ?? "") : shown.value
        if token.isEmpty {
            return "agent-proxy has no sessions' token: its pass-through refuses this computer's sessions' calls to \(endpoint.name). " + fix
        }
        if value.isEmpty {
            return "\(endpoint.name)'s \(header) has no value kept: agent-proxy's pass-through refuses this computer's sessions' calls to it. " + fix
        }
        if value != token {
            return "\(endpoint.name)'s \(header) isn't agent-proxy's mcp/token: its pass-through refuses this computer's sessions' calls to it. " + fix
        }
        return nil
    }

    /// Each endpoint's problem with the pass-through's token, logged.
    func logPassThroughTokenProblems() {
        for endpoint in settings.mcpEndpoints {
            if let problem = passThroughTokenProblem(endpoint) { Self.log("mcp: \(problem)") }
        }
    }
}

/// The header a native session's call to the pass-through shows its token in
/// (VisorAgentProxy's NativeMCPProxy.tokenHeader).
enum NativeMCPProxyHeader {
    static let token = "X-Visor-Proxy"
}

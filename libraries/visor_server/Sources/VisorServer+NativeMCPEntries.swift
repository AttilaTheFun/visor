// The MCP servers the sessions on this computer itself get: those of
// ServerSettings' `mcpEndpoints`, and agent-proxy's MCP entries that are for
// them (`mac` among their `containers`; docs/agent-proxy-host-rules.md).
// An entry's calls go through this computer's pass-through, as a container
// agent's do: it puts the entry's token on and keeps its withheld tools
// back. The server shows it the sessions' token (`mcp/token`), made here
// where there's none; an agent sees neither, nor the address.

import Foundation

extension AgentProxySettings.Entry {
    /// Whether it's an MCP server for the sessions on this computer itself.
    public var isForThisComputer: Bool { mcp && containers.contains(Self.thisComputer) }
}

extension VisorServer {
    /// The endpoints a session on this computer itself can have: the
    /// settings' own, then the entries' (one of the settings' own of the same
    /// name stands).
    var sessionEndpoints: [MCPEndpoint] {
        guard let proxy = settings.agentProxy, let port = proxy.mcp?.port else { return settings.mcpEndpoints }
        let own = Set(settings.mcpEndpoints.map(\.name))
        return settings.mcpEndpoints + proxy.entries.filter { $0.isForThisComputer && $0.problem == nil && !own.contains($0.name) }.map {
            Self.endpoint(of: $0, port: port)
        }
    }

    /// `entry` at the pass-through on `port`, the session named in the
    /// header the entry names for it (the pass-through leaves that one to
    /// the server for a native session's call).
    static func endpoint(of entry: AgentProxySettings.Entry, port: Int) -> MCPEndpoint {
        var headers = [MCPEndpoint.Header(name: proxyTokenHeader, secret: true),
                       MCPEndpoint.Header(name: entry.auth?.sessionHeader ?? "CLIENT_ID", value: "$SESSION_ID")]
        headers.sort { $0.name < $1.name }
        var endpoint = MCPEndpoint(name: entry.name, url: "http://127.0.0.1:\(port)/mcp/\(entry.name)", headers: headers)
        endpoint.secretKeys = [proxyTokenHeader: AgentProxySettings.secretKey(AgentProxySettings.mcpTokenName)]
        return endpoint
    }

    /// The sessions' token for the pass-through, made where there's none (one
    /// that can't be read now is left as it is).
    static func makePassThroughToken() {
        let key = AgentProxySettings.secretKey(AgentProxySettings.mcpTokenName)
        guard case .absent = secrets.lookup(key) else { return }
        secrets.set(key, SecretToken.mint())
        log("agent-proxy: the sessions' token made, for this computer's own sessions' MCP entries")
    }
}

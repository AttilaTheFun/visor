// agent-proxy's MCP upstreams of a server, as Settings shows and changes
// them (VisorServer+AgentProxyUpstreams): listed, one set (its url and where
// containers reach it; a new one made), and one taken out, each an admin's
// call and live in the server's proxy. Secret headers' values are never
// here: `agent-proxy secret-set` keeps them.

import VisorProtocol
import VisorServices

extension VisorAgentServer {
    /// Its upstreams.
    public func agentProxyUpstreams() async throws -> [AgentProxyUpstreamInfo] {
        try Self.upstreams(from: try await upstreamCall("GET", "/agent-proxy/upstreams", body: ""))
    }

    /// The upstream `name` with `url` and `containerHost` (nil: none),
    /// made if there's none: as it is after.
    public func setAgentProxyUpstream(_ name: String, url: String, containerHost: String?) async throws -> AgentProxyUpstreamInfo {
        let body = JSONValue.object(["url": .string(url), "containerHost": containerHost.map { .string($0) } ?? .null]).encoded()
        let text = try await upstreamCall("PUT", "/agent-proxy/upstreams/" + Self.escape(name), body: body)
        guard let upstream = parseJSON(text).flatMap(AgentProxyUpstreamInfo.init(json:)) else {
            throw AgentServerError.message(Self.said(text) ?? "The server didn't say the upstream back")
        }
        return upstream
    }

    /// The upstream `name` taken out: the ones left.
    public func removeAgentProxyUpstream(_ name: String) async throws -> [AgentProxyUpstreamInfo] {
        try Self.upstreams(from: try await upstreamCall("DELETE", "/agent-proxy/upstreams/" + Self.escape(name), body: ""))
    }

    private func upstreamCall(_ method: String, _ path: String, body: String) async throws -> String {
        do {
            return try await callText(method, path, body: body)
        } catch {
            if let answer = VisorHost.http?.body(of: error), let said = Self.said(answer) { throw AgentServerError.message(said) }
            throw error
        }
    }

    static func upstreams(from text: String) throws -> [AgentProxyUpstreamInfo] {
        guard let list = parseJSON(text)?["upstreams"].array else {
            throw AgentServerError.message(Self.said(text) ?? "The server said nothing of its upstreams")
        }
        return list.compactMap(AgentProxyUpstreamInfo.init(json:))
    }
}

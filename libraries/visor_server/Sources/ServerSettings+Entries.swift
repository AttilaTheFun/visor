// The MCP upstreams of before agent-proxy's entries (docs/agent-proxy-host-rules.md,
// "Migration"), made entries once, at the server's start: each upstream an
// entry of its name and url, marked `mcp`, its secret header the entry's auth
// (the keychain item's name kept: no secret moves), a plain header of the
// session's id its `sessionHeader`. An admin key kept for one of them
// (`admin/<server>/authorization`) becomes a second entry for the same url,
// for the admin container alone, `Authorization: Bearer`. The upstreams go
// from the settings once they're entries: the loopback pass-through serves the
// MCP entries from then on (AgentProxyHost), so native sessions' mcpEndpoints
// that point at it go on working.

import Foundation

extension ServerSettings {
    /// The upstreams made entries: what changed, a line each (none: nothing
    /// to do). `adminKeyKept`: whether a secret of that name is kept.
    @discardableResult
    public mutating func migrateUpstreamsToEntries(adminKeyKept: (String) -> Bool) -> [String] {
        guard var proxy = agentProxy, var mcp = proxy.mcp, !mcp.upstreams.isEmpty else { return [] }
        var said: [String] = []
        for upstream in mcp.upstreams where upstream.name != Self.retiredGitHubMCP {
            guard !proxy.entries.contains(where: { $0.name == upstream.name }) else {
                said.append("upstream \(upstream.name) left out: an entry of that name is there already")
                continue
            }
            // Nothing lost: one with more secret headers than an entry has is left as it was.
            guard upstream.secretHeaders.count <= 1 else {
                said.append("upstream \(upstream.name) left as it was: it has \(upstream.secretHeaders.count) secret headers, and an entry has one")
                continue
            }
            let session = upstream.headers.first { $0.value == "$SESSION_ID" }?.key
            let auth = upstream.secretHeaders.first.map { header in
                AgentProxySettings.Entry.Auth(header: header, token: AgentProxySettings.mcpSecretName(upstream: upstream.name, header: header),
                                              sessionHeader: session)
            }
            // Its plain headers kept as they were; the session's id is the auth's sessionHeader (filled by the pass-through).
            let plain = upstream.headers.filter { $0.value != "$SESSION_ID" || auth == nil }
            let entry = AgentProxySettings.Entry(name: upstream.name, url: upstream.url, auth: auth, headers: plain, mcp: true,
                                                 withheldTools: upstream.withheldTools, containerHost: upstream.containerHost)
            if let problem = entry.problem {
                said.append("upstream \(upstream.name) left as it was: \(problem)")
                continue
            }
            proxy.entries.append(entry)
            said.append("upstream \(upstream.name) (\(upstream.url)) is the entry \(upstream.name), for MCP")
            let adminKey = "admin/\(upstream.name)/authorization"
            if adminKeyKept(adminKey) {
                let admin = AgentProxySettings.Entry(name: upstream.name + "-admin", url: upstream.url,
                                                     auth: .init(header: "Authorization", token: adminKey, prefix: "Bearer"),
                                                     containers: [AgentProxySettings.Entry.adminContainer])
                if admin.problem == nil, !proxy.entries.contains(where: { $0.name == admin.name }) {
                    proxy.entries.append(admin)
                    said.append("the admin container's key for \(upstream.name) is the entry \(admin.name)")
                }
            }
            mcp.upstreams.removeAll { $0.name == upstream.name }
        }
        guard !said.isEmpty else { return [] }
        proxy.mcp = mcp
        agentProxy = proxy
        return said
    }
}

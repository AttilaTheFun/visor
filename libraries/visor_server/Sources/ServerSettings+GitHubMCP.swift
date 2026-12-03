// gh_mcp retired (Logan, 3 Dec 2026): GitHub's MCP tools go. Container
// sessions reach GitHub through agent-proxy's relay, its GitHubGate holding
// the bot's rules (docs/agent-proxy.md); native sessions use `gh` and `git`
// with the user's own sign-in on their Mac, no MCP between. So the settings
// that sent sessions to a gh MCP are taken out where they are found, at
// the server's start, before agent-proxy reads settings.json: an
// `mcpEndpoints` entry named `gh`, an `agentProxy.mcp` upstream named
// `gh` (the standalone gh_mcp on 7470), and `agentProxy.gh` (its
// in-process copy). Each start takes out any that came back.

extension ServerSettings {
    /// The name the retired gh MCP went by, as an endpoint and an upstream.
    public static let retiredGitHubMCP = "gh"

    /// The gh MCP's settings taken out: what was, in a few words each (none:
    /// nothing to take out).
    @discardableResult
    public mutating func retireGitHubMCP() -> [String] {
        var retired: [String] = []
        let endpoints = mcpEndpoints.filter { $0.name == Self.retiredGitHubMCP }
        if !endpoints.isEmpty {
            mcpEndpoints.removeAll { $0.name == Self.retiredGitHubMCP }
            retired += endpoints.map { "the mcpEndpoint gh (\($0.url))" }
        }
        if var proxy = agentProxy {
            if var mcp = proxy.mcp, mcp.upstreams.contains(where: { $0.name == Self.retiredGitHubMCP }) {
                retired += mcp.upstreams.filter { $0.name == Self.retiredGitHubMCP }.map { "agentProxy's upstream gh (\($0.url))" }
                mcp.upstreams.removeAll { $0.name == Self.retiredGitHubMCP }
                proxy.mcp = mcp
            }
            if proxy.gh != nil {
                proxy.gh = nil
                retired.append("agentProxy.gh (gh_mcp in agent-proxy)")
            }
            agentProxy = proxy
        }
        return retired
    }
}

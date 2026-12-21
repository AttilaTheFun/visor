// The Sessions container's agents and agent-proxy's MCP pass-through
// (docs/containers.md, "MCP in the container"; 0.72.1): Nimbus's MCP (Logan,
// 25 Nov 2026: "agents can talk to the visor and nimbus mcps"; gh there is
// the gh CLI through the GitHub gate, oss is retired) reaches a container's
// agent at `http://mcp.agent.internal/mcp/nimbus`, the relay's dial-in to the
// pass-through, and each call shows the agent's own token, never the
// sessions' token (`mcp/token`), which never goes into the container. Its
// harness asks its wrapper's stream for that token (DrivenMCP: a week's,
// for MCP alone, as the container runner mints it), and agent-proxy, in this
// same process, asks here whose it is.

import Foundation

extension VisorServer {
    /// The session a call to agent-proxy's MCP pass-through acts as, when
    /// `token` is the own token of an agent running in the Sessions container
    /// now (ContainerRunner.passThroughSession); nil for any other.
    public func passThroughSession(for token: String) -> String? {
        containerRunner.passThroughSession(for: token)
    }

    /// Whether a pass-through call's token is an admin container agent's
    /// (AdminMCP): the agent it names one this server placed in the admin
    /// container, still its session's agent there, the session with a
    /// current placement (adminMover). Never what the guest says.
    public func passThroughIsAdmin(for token: String) -> Bool {
        guard let caller = containerRunner.passThroughAgent(for: token), caller.container == .admin else { return false }
        return adminMover(session: caller.session, agent: caller.agent) != nil
    }

    /// What agent-proxy's pass-through asks first, on its own thread, with
    /// no wait on this server: whether `token` may be a runner's agent's of
    /// this server's (signed with a live key of its own, for
    /// `visor.runner-agent`, unexpired: AgentTokens.passThroughCheck). One
    /// that can't be is refused at once, never waited on (NCH's check of
    /// #536: forged tokens would fill the pass-through's places).
    public var passThroughTokenCheck: @Sendable (String) -> Bool {
        agentTokens.passThroughCheck
    }

    /// Each server agent-proxy's MCP pass-through serves, by its name, at
    /// its URL in the container: what the Sessions container's Claude is
    /// told of keeps Nimbus's alone (ContainerClaudeMCP.served). None without
    /// agent-proxy, or without the pass-through.
    public nonisolated static func containerMCPServers(_ settings: AgentProxySettings?) -> [String: String] {
        var servers: [String: String] = [:]
        for name in settings?.passThroughServers ?? [] { servers[name] = AgentProxySettings.containerURL(of: name) }
        return servers
    }

    /// The MCP entries the container of `lease` is told of, each at the
    /// pass-through, which serves it with its credential (none without the
    /// pass-through).
    public nonisolated static func containerMCPEntries(_ settings: AgentProxySettings?, lease: String) -> [String: String] {
        guard let settings, settings.mcp != nil else { return [:] }
        var entries: [String: String] = [:]
        for name in settings.mcpServers(forLease: lease).keys where AgentProxySettings.isServerName(name) {
            entries[name] = AgentProxySettings.containerURL(of: name)
        }
        return entries
    }

    /// The container's Claude folder (CLAUDE_CONFIG_DIR), on the Sessions
    /// volume at `sessions`.
    public nonisolated static func containerClaudeFolder(sessions: String) -> String {
        containerClaudeEnvironment(sessions: sessions)["CLAUDE_CONFIG_DIR"] ?? sessions + "/.claude"
    }
}

// Codex in the Sessions container (docs/containers.md, "Codex"): a session
// started there with Codex runs agent_protocol's wrapper with its `codex`
// harness (`codex app-server`), as a native Codex session's dial-in does.
// Its Codex folder is on Sessions (`CODEX_HOME=<Sessions>/.codex`), beside
// the container's Claude folder, so its sign-in and its threads survive the
// container, and are the container's own, never this computer's ~/.codex.
// Like Claude there, it has gh's placeholder token and agent-proxy's
// authorities, and it says it's in a container, so the wrapper gives it
// Codex's full access there (the container is its sandbox).

import Foundation
import VisorProtocol

extension VisorServer {
    /// The agents a session in the Sessions container can run.
    nonisolated static let containerAgents: [AgentKind] = [.claude, .codex]

    /// The harness a container agent for `agent` runs: Codex's for Codex;
    /// else the runner's (Claude's, or a test's).
    nonisolated static func containerHarness(for agent: AgentKind, runner: String) -> String {
        agent == .codex && runner == "claude" ? "codex" : runner
    }

    /// The environment of `agent`'s harness in the container, its Claude or
    /// Codex folder on the Sessions volume at `sessions`.
    nonisolated static func containerAgentEnvironment(_ agent: AgentKind, sessions: String, git: ContainerGitIdentity? = nil,
                                                      signedIn: Bool = false) -> [String: String] {
        agent == .codex ? containerCodexEnvironment(sessions: sessions, git: git)
            : containerClaudeEnvironment(sessions: sessions, git: git, signedIn: signedIn)
    }

    /// Codex's environment in the container: its folder on Sessions, gh's
    /// placeholder, agent-proxy's authorities, git's identity when given,
    /// and that it runs in a container.
    nonisolated static func containerCodexEnvironment(sessions: String, git: ContainerGitIdentity? = nil) -> [String: String] {
        ["CODEX_HOME": containerCodexFolder(sessions: sessions),
         "GH_TOKEN": containerGitHubPlaceholder,
         "NODE_EXTRA_CA_CERTS": containerAuthoritiesInGuest,
         "AGENT_IN_CONTAINER": "1"].merging(git?.environment ?? [:]) { kept, _ in kept }
    }

    /// The container's Codex folder (CODEX_HOME), on the Sessions volume at
    /// `sessions` (the guest's path).
    nonisolated static func containerCodexFolder(sessions: String) -> String { sessions + "/.codex" }

    /// The container's Codex folder made, where it isn't (Codex refuses a
    /// CODEX_HOME that isn't there), at its host's path: only its owner's.
    func makeContainerCodexFolder(in container: any SessionsContainer, sessions: String) {
        let host = container.onHost(Self.containerCodexFolder(sessions: sessions))
        guard !FileManager.default.fileExists(atPath: host) else { return }
        do {
            try FileManager.default.createDirectory(atPath: host, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            Self.log("container: the Codex folder \(host) couldn't be made: \(error)")
        }
    }

    /// What Move Back says of a Codex session in the container.
    nonisolated static let codexStaysInContainer = "Codex sessions stay in the Sessions container for now: Move Back carries Claude Code sessions."

    /// The pass-through's servers a container's Codex is given: those a
    /// container's agents are (agent-proxy's NativeMCPProxy.containerServers,
    /// which a test holds this to).
    public nonisolated static let containerCodexServed: Set<String> = ["nimbus", "nimbus-devices"]

    /// The variable Codex reads its pass-through token from (its
    /// `bearer_token_env_var`): the agent's own token for agent-proxy's MCP
    /// pass-through, for MCP alone, ending with its agent.
    nonisolated static let containerMCPTokenVariable = "VISOR_MCP_TOKEN"

    /// Codex's further MCP servers in the container (AgentSpec.mcp_servers,
    /// agent_protocol 0.18.0): each pass-through server it's given, at its
    /// URL there, its bearer from `containerMCPTokenVariable`.
    nonisolated static func containerCodexMCPServers(_ settings: AgentProxySettings?) -> [String: [String: String]] {
        var servers: [String: [String: String]] = [:]
        for (name, url) in containerMCPServers(settings) where containerCodexServed.contains(name) {
            servers[name] = ["type": "http", "url": url, "bearerTokenEnvVar": containerMCPTokenVariable]
        }
        return servers
    }
}

// What Claude Code in a container is given (docs/containers.md, "Claude's
// sign-in"): its Claude folder on the container's own area, where its own
// sign-in is (`/login` in a session there), gh's placeholder, and
// agent-proxy's authorities. No Claude credential: Visor keeps none for it.

import Foundation
import VisorProtocol

extension VisorServer {
    /// The environment of Claude Code in the container, its agents' and the
    /// server's own `claude -p` there: its Claude folder on Sessions
    /// (`<sessions>/.claude`), whose sign-in is the container's own; gh's
    /// placeholder token, which agent-proxy's
    /// GitHub gate takes off (and sends its own token in its place, or none
    /// for a read when none is configured), and agent-proxy's authorities
    /// for Node's TLS (the engine's ContainerEngine.authoritiesInGuest; the
    /// system's trust has them too). With `git`, git's author and committer
    /// (VisorServer+ContainerGitIdentity): the agents' alone.
    nonisolated static func containerClaudeEnvironment(sessions: String, git: ContainerGitIdentity? = nil) -> [String: String] {
        let environment = ["CLAUDE_CONFIG_DIR": sessions + "/.claude",
                           "GH_TOKEN": containerGitHubPlaceholder,
                           "NODE_EXTRA_CA_CERTS": containerAuthoritiesInGuest]
        return environment.merging(git?.environment ?? [:]) { kept, _ in kept }
    }

    /// gh's token in the container: a placeholder, never a credential, so
    /// that gh sends its requests at all (without one it asks to log in).
    /// agent-proxy's GitHub gate takes off whatever authorization comes.
    nonisolated static let containerGitHubPlaceholder = "visor-agent-proxy"

    /// agent-proxy's authorities' certificates in the container, one file
    /// (ContainerEngine.authoritiesInGuest, which carries them in).
    nonisolated static let containerAuthoritiesInGuest = "/opt/visor/trust/agent-proxy-ca.pem"

    /// What `/login` in a Codex session placed in the admin container is told.
    nonisolated static let adminCodexSignIn = "The admin container has no Codex sign-in of its own yet: "
        + "/login in a Codex session works on this computer and in the Sessions container."
}

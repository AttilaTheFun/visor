// Claude's sign-in in the Sessions container (docs/containers.md, "Claude's
// sign-in"): the container's own, made by `/login` in a session placed there
// (ContainerClaudeSignIn) and kept by Claude Code in the agents' Claude
// folder on Sessions, which it refreshes itself. Nothing of it passes
// through the server or agent-proxy, which sends Anthropic's traffic on as
// plain egress.
//
// What Settings shows of it is `claudeSignedIn` in the container's status:
// `claude auth status` asked in the container while it runs (its exit status
// alone; nothing it prints is kept or logged), at most once a minute.
//
// Until 0.91, agent-proxy kept `claude setup-token` tokens for the
// container and put them on each request; those secrets are deleted at
// start (forgetRetiredClaudeAccounts).

import Foundation
import VisorProtocol

extension VisorServer {
    /// The secrets agent-proxy's Claude accounts were kept as, before the
    /// container signed in by itself: the legacy token, the index of names
    /// (`claude/accounts`), and each name's token (`claude/oauth-token/<name>`).
    nonisolated static let retiredClaudeTokenKey = AgentProxySettings.secretKey("claude/oauth-token")
    nonisolated static let retiredClaudeAccountsKey = AgentProxySettings.secretKey("claude/accounts")
    /// Anthropic's authority, which agent-proxy opened api.anthropic.com
    /// with: its certificate and key.
    nonisolated static let retiredAnthropicAuthorityKeys = ["agent-proxy/anthropic-ca.pem", "agent-proxy/anthropic-ca-key.pem"]

    /// Deletes agent-proxy's Claude accounts, kept before the container
    /// signed in by itself, their report beside agent-proxy's data, and
    /// Anthropic's authority (its key, and its certificate there); said once
    /// there were some. Never a token in the log.
    static func forgetRetiredClaudeAccounts(dataFolder: URL) {
        var names: [String] = []
        if case .found(let text) = secrets.lookup(retiredClaudeAccountsKey),
           let index = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
            names = (index["names"] as? [String] ?? []).filter { name in
                (1...40).contains(name.count) && !name.hasPrefix(".") && !name.contains("/")
            }
        }
        var removed = 0
        for key in [retiredClaudeTokenKey, retiredClaudeAccountsKey] + names.map({ retiredClaudeTokenKey + "/" + $0 }) {
            if case .found = secrets.lookup(key) { removed += 1 }
            secrets.set(key, nil)
        }
        for key in retiredAnthropicAuthorityKeys { secrets.set(key, nil) }
        for file in ["agent-proxy/claude-accounts.json", "agent-proxy/anthropic-ca.pem"] {
            try? FileManager.default.removeItem(at: dataFolder.appendingPathComponent(file))
        }
        if removed > 0 {
            log("agent-proxy's Claude accounts are retired: \(removed) of their secret(s) deleted. The Sessions container signs in "
                + "by itself: /login in a session there")
        }
    }

    /// How long a `claude auth status` answer stands.
    static let claudeSignedInFresh: TimeInterval = 60

    /// Whether the Sessions container's Claude is signed in: asked of the
    /// container while it runs (at most once a minute; `refresh` asks again
    /// sooner, as `GET /api/container` does past a few seconds), nil while
    /// it isn't or can't say.
    func containerClaudeSignedIn(running: Bool, refresh: Bool = false) async -> Bool? {
        guard running, let container = sessionsContainer, let environment = containerClaudeEnvironment() else {
            containerClaudeSignIn = nil
            return nil
        }
        let now = Date()
        if let held = containerClaudeSignIn,
           now.timeIntervalSince(held.asked) < (refresh ? 5 : Self.claudeSignedInFresh) { return held.signedIn }
        let command = ContainerCommand(arguments: ["claude", "auth", "status"], environment: environment, limit: .seconds(20))
        guard let ran = try? await container.run(command), !ran.stopped else { return containerClaudeSignIn?.signedIn }
        let signedIn = Self.claudeSignedIn(status: ran.status, printed: ran.text)
        containerClaudeSignIn = (signedIn, now)
        return signedIn
    }

    /// What `claude auth status` said: its JSON's `loggedIn` where it printed
    /// that, else its exit status (0: signed in).
    nonisolated static func claudeSignedIn(status: Int32, printed: String) -> Bool {
        if let start = printed.firstIndex(of: "{"), let end = printed.lastIndex(of: "}"), start < end,
           let object = try? JSONSerialization.jsonObject(with: Data(printed[start...end].utf8)) as? [String: Any],
           let loggedIn = object["loggedIn"] as? Bool {
            return loggedIn
        }
        return status == 0
    }

    /// The environment of Claude Code in the container, its agents' and the
    /// server's own `claude -p` there: its Claude folder on Sessions
    /// (`<sessions>/.claude`), where its own sign-in is kept (`/login` in a
    /// session there), gh's placeholder token, which agent-proxy's
    /// GitHub gate takes off (and sends its own token in its place, or none
    /// for a read when none is configured), and agent-proxy's authorities
    /// for Node's TLS (the engine's ContainerEngine.authoritiesInGuest; the
    /// system's trust has them too). With `git`, git's author and committer
    /// (VisorServer+ContainerGitIdentity): the agents' alone.
    nonisolated static func containerClaudeEnvironment(sessions: String, git: ContainerGitIdentity? = nil) -> [String: String] {
        ["CLAUDE_CONFIG_DIR": sessions + "/.claude",
         "GH_TOKEN": containerGitHubPlaceholder,
         "NODE_EXTRA_CA_CERTS": containerAuthoritiesInGuest].merging(git?.environment ?? [:]) { kept, _ in kept }
    }

    /// gh's token in the container: a placeholder, never a credential, so
    /// that gh sends its requests at all (without one it asks to log in).
    /// agent-proxy's GitHub gate takes off whatever authorization comes.
    nonisolated static let containerGitHubPlaceholder = "visor-agent-proxy"

    /// agent-proxy's authorities' certificates in the container, one file
    /// (ContainerEngine.authoritiesInGuest, which carries them in).
    nonisolated static let containerAuthoritiesInGuest = "/opt/visor/trust/agent-proxy-ca.pem"

    /// What `/login` in a session placed in the admin container is told:
    /// it has no sign-in of its own yet.
    nonisolated static let adminSignIn = "This session runs in the admin container, which has no sign-in of its own yet: "
        + "/login works in sessions on this computer and in the Sessions container."
}

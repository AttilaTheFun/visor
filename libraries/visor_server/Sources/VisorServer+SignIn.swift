// `/login` in a Claude session: Claude Code signed in again from wherever
// the user is, for when its sign-in expired (it said "Please run /login").
// The page to sign in at is the session's state until the sign-in ends;
// the code that page shows comes back as `signIn`. Signed in, the agent is
// made again on the new sign-in. In a session placed in the Sessions
// container, the sign-in is the container's own: `claude auth login` runs
// there (ContainerClaudeSignIn), into its Claude folder on Sessions, never
// this computer's. A Codex session there signs in Codex there instead
// (VisorServer+ContainerCodexLogin). The admin container has none yet.

import Foundation
import VisorAgent
import VisorProtocol
import VisorSystem

extension VisorServer {
    /// What `/login` and its options are, when the words are that: the
    /// options for `claude auth login` (`--console`, `--sso`, `--email …`);
    /// `["cancel"]` to give up a sign-in under way.
    static func signInArguments(_ text: String) -> [String]? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.first == "/login" else { return nil }
        return Array(words.dropFirst())
    }

    /// The command that starts it, beside Claude Code's own.
    static let signInCommand = SlashCommand(name: "login", description: "Sign in to Claude again, from here (when its sign-in has expired)",
                                            argumentHint: "[--console]")

    func startSignIn(_ record: SessionRecord, arguments: [String]) {
        record.signIn?.cancel()
        record.signIn = nil
        if arguments == ["cancel"] { return broadcast(record.ephemeralEnvelope, session: record) }
        let signIn: any AgentSignIn
        switch container(of: record) {
        case .admin:
            return tell(record, Self.adminSignIn)
        case .sessions:
            guard let engine = sessionsContainer, let environment = containerSignInEnvironment(),
                  let sessions = engine.sharedFolders.first else {
                return tell(record, "The sign-in could not start: this server has no Sessions container.")
            }
            // Codex's: its device sign-in, its code told in the session.
            if record.info.agent == .codex { return startContainerCodexSignIn(record, container: engine, sessions: sessions) }
            signIn = ContainerClaudeSignIn(container: engine, environment: environment, arguments: arguments)
        case nil:
            guard let claude = ToolPath.resolve("claude") else {
                return tell(record, "Claude Code is not installed on this computer.")
            }
            do {
                signIn = try ClaudeSignIn(claude: claude, arguments: arguments, environment: ToolPath.environment())
            } catch {
                return tell(record, "The sign-in could not start: \(error)")
            }
        }
        follow(signIn, of: record)
    }

    /// The environment of `claude auth login` in the Sessions container: the
    /// agents' own (their Claude folder and agent-proxy's authorities),
    /// without the credential's placeholder, which would stand in for the
    /// sign-in; nil when it shares no Sessions volume.
    func containerSignInEnvironment() -> [String: String]? {
        guard var environment = containerClaudeEnvironment() else { return nil }
        environment["CLAUDE_CODE_OAUTH_TOKEN"] = nil
        return environment
    }

    /// `signIn` as `record`'s, its page and its end told to the session.
    private func follow(_ signIn: any AgentSignIn, of record: SessionRecord) {
        signIn.onURL = { [weak self, weak record] _ in
            guard let self, let record, record.signIn === signIn else { return }
            self.broadcast(record.ephemeralEnvelope, session: record)
        }
        signIn.onEnd = { [weak self, weak record] signedIn, said in
            guard let self, let record, record.signIn === signIn else { return }
            record.signIn = nil
            if signedIn {
                self.tell(record, "Signed in to Claude again. The agent starts afresh on the new sign-in.")
                // Here, a stopped agent is left stopped: the next start is on
                // the new sign-in. In the container, it's started on it
                // whatever its state, as one stopped there was most likely
                // stopped for want of it.
                let restart = { [weak self, weak record] in
                    guard let self, let record, !record.info.archived,
                          record.info.agentState == .running || self.isInContainer(record) else { return }
                    self.restartAgent(record)
                }
                // In the Sessions container: its sign-in asked again first, so
                // the agent starts without the placeholder, on its own.
                if self.container(of: record) == .sessions {
                    Task { @MainActor [weak self] in
                        _ = await self?.checkContainerClaudeSignIn(force: true)
                        restart()
                        // The other sessions' agents too, if it's another account.
                        self?.moveAgentsOntoContainerAccount()
                    }
                } else {
                    restart()
                }
            } else {
                self.tell(record, "The sign-in did not finish" + (said.isEmpty ? "." : ": " + said))
            }
        }
        record.signIn = signIn
        Self.log("sign-in for \(record.info.id) started")
    }

    /// The code the sign-in page showed: to the sign-in under way.
    func performSignIn(_ envelope: Envelope) {
        guard let record = session(envelope.session), let code = envelope.text, !code.isEmpty else { return }
        record.signIn?.submit(code)
    }

    /// Tells the session's user something, as a notice.
    func tellSignIn(_ record: SessionRecord, _ words: String) { tell(record, words) }

    /// Tells the session's user something, as a notice.
    private func tell(_ record: SessionRecord, _ words: String) {
        if let envelope = record.apply(.notice(words)) { broadcast(envelope, session: record) }
    }
}

// `/login` in a Claude session: Claude Code signed in again from wherever
// the user is, for when its sign-in expired (it said "Please run /login").
// The page to sign in at is the session's state until the sign-in ends;
// the code that page shows comes back as `signIn`. Signed in, the agent is
// made again on the new sign-in. In a session placed in a container, the
// sign-in is that container's own: `claude auth login` runs there
// (ContainerClaudeSignIn), into its Claude folder on its own area, never
// this computer's or the other container's. A Codex session signs in
// Codex the same way, here or in the Sessions container
// (VisorServer+ContainerCodexLogin).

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

    /// The command that starts it, beside `agent`'s own; nil for one Visor
    /// can't sign in.
    static func signInCommand(for agent: AgentKind) -> SlashCommand? {
        switch agent {
        case .claude: SlashCommand(name: "login", description: "Sign in to Claude again, from here (when its sign-in has expired)",
                                   argumentHint: "[--console]")
        case .codex: SlashCommand(name: "login", description: "Sign in to Codex again, from here (when its sign-in has expired)", argumentHint: "")
        case .antigravity: SlashCommand(name: "login", description: "Sign in to Antigravity with Google, from here", argumentHint: "")
        case .unavailable: nil
        }
    }

    func startSignIn(_ record: SessionRecord, arguments: [String]) {
        record.signIn?.cancel()
        record.signIn = nil
        // Another account pays for it, whose key isn't signed in to here.
        guard record.info.route == nil else {
            return tell(record, "\(record.info.agentTitle) doesn't use \(record.info.agent.title)'s sign-in, so there is nothing to sign in to here.")
        }
        if arguments == ["cancel"] { return broadcast(record.ephemeralEnvelope, session: record) }
        let signIn: any AgentSignIn
        switch container(of: record) {
        case let placed?:
            guard let engine = engine(for: placed), let environment = containerClaudeEnvironment(in: placed),
                  let sessions = engine.sharedFolders.first else {
                return tell(record, "The sign-in could not start: this server has no \(placed == .sessions ? "Sessions" : "admin") container.")
            }
            // Codex's: its device sign-in, its code told in the session.
            if record.info.agent == .codex {
                guard placed == .sessions else { return tell(record, Self.adminCodexSignIn) }
                return followCodexSignIn(ContainerCodexSignIn(container: engine, environment: Self.containerCodexEnvironment(sessions: sessions)),
                                         of: record, inContainer: true)
            }
            if record.info.agent == .antigravity {
                guard !antigravity.removing else { return tell(record, Self.antigravityBeingRemoved) }
                guard placed == .sessions, let google = antigravitySignIn() else { return tell(record, Self.antigravityNotInstalled) }
                tell(record, Self.antigravityBeforeSignIn)
                return follow(google, of: record)
            }
            signIn = ContainerClaudeSignIn(container: engine, environment: environment, arguments: arguments)
        case nil where record.info.agent == .codex:
            // This computer's own, for all its native Codex sessions.
            guard let codex = ToolPath.resolve("codex") else {
                return tell(record, "Codex is not installed on this computer.")
            }
            do {
                return followCodexSignIn(try CodexSignIn(codex: codex, environment: ToolPath.environment()), of: record, inContainer: false)
            } catch {
                return tell(record, "The sign-in could not start: \(error)")
            }
        case nil where record.info.agent == .antigravity:
            return tell(record, Self.antigravityNotInstalled)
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
                let agent = record.info.agent
                self.tell(record, agent == .antigravity ? "Signed in to Antigravity in the Sessions container. The agent starts afresh on the new sign-in."
                    : "Signed in to Claude again. The agent starts afresh on the new sign-in.")
                // Here, a stopped agent is left stopped: the next start is on
                // the new sign-in. In the container, it's started on it
                // whatever its state, as one stopped there was most likely
                // stopped for want of it.
                let restart = { [weak self, weak record] in
                    guard let self, let record, !record.info.archived,
                          record.info.agentState == .running || self.isInContainer(record) else { return }
                    self.restartAgent(record)
                }
                // In a container: its sign-in asked again first, so the
                // agent is known to start on it.
                if agent == .antigravity {
                    Task { @MainActor [weak self] in
                        _ = await self?.checkAntigravitySignIn(force: true)
                        restart()
                        self?.deliverHeldForSignIn(in: .sessions)
                    }
                } else if let placed = self.container(of: record) {
                    Task { @MainActor [weak self] in
                        _ = await self?.checkContainerClaudeSignIn(in: placed, force: true)
                        restart()
                        // The other sessions' agents there too, if it's
                        // another account than theirs.
                        self?.moveAgentsOntoContainerAccount(in: placed)
                        self?.deliverHeldForSignIn(in: placed)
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

    /// What `/login` says in an Antigravity session before its page opens.
    nonisolated static let antigravityBeforeSignIn = "Antigravity signs in with your Google account, under Google's terms "
        + "(https://antigravity.google/terms). Google may use what you and the agent say to improve its products, depending on your "
        + "account and settings: look at them once you're signed in. Any agent in the Sessions container can read this sign-in."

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

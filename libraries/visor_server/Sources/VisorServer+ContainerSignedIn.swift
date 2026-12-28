// Whether a container is signed in to Claude by itself (docs/containers.md,
// "Claude's sign-in"): `/login` in a session there leaves Claude Code's
// own credentials in the agents' Claude folder on its own area (Sessions,
// or the admin container's Admin area: neither sees the other's). Signed in
// means both: that folder's `.credentials.json` is there (at its host's
// path), and `claude auth status` in the container, asked last, said
// `loggedIn`. Its agents send that sign-in's bearer, which agent-proxy passes
// on as it came: there is no other way in, and Visor keeps no credential for
// them. While a container has no sign-in, a Claude session there starts no
// turn: what it's sent waits, and the session says to send /login
// (waitsForSignIn). It goes over once the container is signed in, from this
// session or another.
//
// `claude auth status`'s answer is held a minute, and nothing it prints is
// kept or logged. It's asked by Settings (`claudeSignedIn` in the container's
// status) and by the account's watch only while the container runs, before
// an agent starts there while it isn't known to be signed in (which starts
// the container, as the agent is about to), and after `/login` signs in.

import Foundation
import VisorProtocol

extension VisorServer {
    /// How long a `claude auth status` answer stands.
    static let claudeSignedInFresh: TimeInterval = 60

    /// `placed`'s Claude credentials file, at its host's path; nil without
    /// an area shared.
    func containerClaudeCredentialsFile(in placed: PlacedContainer = .sessions) -> URL? {
        guard let share = engine(for: placed)?.sessionsShare else { return nil }
        return URL(fileURLWithPath: share.host).appendingPathComponent(".claude/.credentials.json")
    }

    private func hasClaudeCredentialsFile(in placed: PlacedContainer) -> Bool {
        containerClaudeCredentialsFile(in: placed).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// Whether `placed` is signed in by itself now: its credentials file
    /// there, and the last check said so.
    func containerSignedInByItself(_ placed: PlacedContainer = .sessions) -> Bool {
        hasClaudeCredentialsFile(in: placed) && containerClaudeSignIns[placed]?.signedIn == true
    }

    /// `claude auth status` asked in `placed` (held `claudeSignedInFresh`,
    /// unless `force`): what it said, or nil when it couldn't be asked (the
    /// answer held before stands). Only while it runs, unless `starting` it.
    /// `running`: its state, where the caller has it already (so its
    /// status isn't asked again).
    @discardableResult
    func checkContainerClaudeSignIn(in placed: PlacedContainer = .sessions, force: Bool = false, running: Bool? = nil,
                                    starting: Bool = false) async -> Bool? {
        let now = Date()
        if !force, let held = containerClaudeSignIns[placed], now.timeIntervalSince(held.asked) < Self.claudeSignedInFresh { return held.signedIn }
        guard let container = engine(for: placed), let environment = containerClaudeEnvironment(in: placed) else { return nil }
        if !starting {
            let isRunning: Bool
            if let running { isRunning = running } else { isRunning = await container.status().state == .running }
            guard isRunning else { return nil }
        }
        let command = ContainerCommand(arguments: ["claude", "auth", "status"], environment: environment, limit: .seconds(20))
        guard let ran = try? await container.run(command), !ran.stopped else { return nil }
        let signedIn = Self.claudeSignedIn(status: ran.status, printed: ran.text)
        containerClaudeSignIns[placed] = (signedIn, now)
        return signedIn
    }

    /// Whether an agent starting in `placed` starts on its own sign-in: asked
    /// first where its credentials are there but it isn't known to be
    /// signed in (a server just started, or a sign-in made there since).
    /// Asked in a container that isn't running too: the agent's start would
    /// start it anyway. With no answer, credentials that name an account
    /// are taken as a sign-in.
    func containerSignedInForStart(in placed: PlacedContainer = .sessions) async -> Bool {
        guard hasClaudeCredentialsFile(in: placed) else { return false }
        if containerSignedInByItself(placed) { return true }
        let asking = containerClaudeAsking[placed] ?? Task { await self.checkContainerClaudeSignIn(in: placed, starting: true) }
        containerClaudeAsking[placed] = asking
        let answer = await asking.value
        containerClaudeAsking[placed] = nil
        if answer == nil, containerClaudeSignIns[placed] == nil { return containerClaudeAccount(in: placed) != nil }
        return containerSignedInByItself(placed)
    }

    /// Whether `placed` has no Claude sign-in, by its credentials file alone
    /// (nothing asked of the container): none, or one without Claude's
    /// (Claude Code keeps its MCP servers' sign-ins in it too). One that
    /// can't be read isn't known to be signed out.
    func containerIsSignedOut(_ placed: PlacedContainer) -> Bool {
        guard let file = containerClaudeCredentialsFile(in: placed) else { return false }
        guard FileManager.default.fileExists(atPath: file.path) else { return true }
        guard let data = try? Data(contentsOf: file),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return object["claudeAiOauth"] == nil
    }

    /// Whether the Sessions container has no Codex sign-in (its `auth.json`).
    var containerCodexIsSignedOut: Bool {
        guard let container = sessionsContainer, let folder = containerCodexFolderOnHost(container) else { return false }
        return !FileManager.default.fileExists(atPath: folder.appendingPathComponent("auth.json").path)
    }

    /// Whether what `record` is sent must wait for a sign-in: a session on
    /// its container's own account, in a container with none for its agent.
    /// Its session is told so, and how to sign in.
    func waitsForSignIn(_ record: SessionRecord) -> Bool {
        guard record.info.route == nil, let placed = container(of: record), isSignedOut(record.info.agent, in: placed) else {
            record.heldForSignIn = false
            return false
        }
        record.heldForSignIn = true
        tellSignIn(record, Self.signInFirst(placed, for: record.info.agent))
        // Signed in by hand there since: asked again, and given what waits.
        if record.info.agent == .antigravity {
            Task { [weak self] in
                if await self?.checkAntigravitySignIn() == true { self?.deliverHeldForSignIn(in: placed) }
            }
        }
        return true
    }

    private func isSignedOut(_ agent: AgentKind, in placed: PlacedContainer) -> Bool {
        switch agent {
        case .claude: containerIsSignedOut(placed)
        case .codex: placed == .sessions && containerCodexIsSignedOut
        // As it last said itself; not asked yet isn't known to be signed out.
        case .antigravity: placed == .sessions && antigravity.signedIn == false
        case .unavailable: false
        }
    }

    /// What a session whose container isn't signed in is told.
    nonisolated static func signInFirst(_ placed: PlacedContainer, for agent: AgentKind = .claude) -> String {
        "\(placed.Named) isn't signed in to \(agent == .claude ? "Claude" : agent.title). Send /login here to sign in; "
            + "what was sent waits, and goes over then."
    }

    /// The sessions in `placed` whose words waited for a sign-in, now that
    /// there is one: an agent that started without it started again on it
    /// (what waits goes to the new one), any other given what waits.
    /// Codex and Antigravity read their sign-in as they start: always
    /// started again.
    func deliverHeldForSignIn(in placed: PlacedContainer) {
        for record in sessions where record.heldForSignIn && container(of: record) == placed && !record.info.archived
            && !record.info.busy && !record.waits && !isSignedOut(record.info.agent, in: placed) {
            let startsAgain = record.info.agent != .claude
            guard startsAgain || containerSignedInByItself(placed) else { continue }
            record.heldForSignIn = false
            // Nothing waits any more: its agent moves as any other does
            // (moveAgentsOntoContainerAccount).
            guard startsAgain || !record.info.queued.isEmpty else { continue }
            if startsAgain || record.startedOnAccount == Self.noAccountOfItsOwn {
                resumeDriven(record, why: "restarting, on \(placed.named)'s new sign-in, the agent of")
            } else {
                deliverQueued(record)
            }
        }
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
}

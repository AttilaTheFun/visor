// Whether a container is signed in to Claude by itself (docs/containers.md,
// "Claude's credential"): `/login` in a session there leaves Claude Code's
// own credentials in the agents' Claude folder on its own area (Sessions,
// or the admin container's Admin area: neither sees the other's). Signed in
// means both: that folder's `.credentials.json` is there (at its host's
// path), and `claude auth status` in the container, asked last, said
// `loggedIn`. Until then its agents keep the credential's placeholder and
// agent-proxy puts its own credential on their requests; from then on they
// start without it, send their own bearer, and agent-proxy passes that on as
// it came.
//
// `claude auth status` runs without the placeholder (which would stand in
// for a sign-in); its answer is held a minute, and nothing it prints is kept
// or logged. It's asked by Settings (`claudeSignedIn` in the container's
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
        guard let container = engine(for: placed), let environment = containerSignInEnvironment(in: placed) else { return nil }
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

    /// Whether an agent starting in `placed` goes without the placeholder:
    /// asked first where its credentials are there but it isn't known to be
    /// signed in (a server just started, or a sign-in made there since).
    /// Asked in a container that isn't running too: the agent's start would
    /// start it anyway, and on the placeholder it would use the old shared
    /// token's account. With no answer, credentials that name an account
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

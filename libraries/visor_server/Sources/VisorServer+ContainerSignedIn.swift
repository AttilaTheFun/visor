// Whether the Sessions container is signed in to Claude by itself
// (docs/containers.md, "Claude's credential"): `/login` in a session there
// leaves Claude Code's own credentials in the agents' Claude folder on
// Sessions. Signed in means both: that folder's `.credentials.json` is
// there (at its host's path), and `claude auth status` in the container,
// asked last, said `loggedIn`. Until then its agents keep the credential's
// placeholder and agent-proxy puts its own credential on their requests;
// from then on they start without it, send their own bearer, and
// agent-proxy passes that on as it came.
//
// `claude auth status` runs without the placeholder (which would stand in
// for a sign-in), only while the container runs; its answer is held a
// minute, and nothing it prints is kept or logged. It's asked by Settings
// (`GET /api/container`, `claudeSignedIn`), before an agent starts there
// while the answer isn't known, and after `/login` signs in.

import Foundation
import VisorProtocol

extension VisorServer {
    /// How long a `claude auth status` answer stands.
    static let claudeSignedInFresh: TimeInterval = 60

    /// The container's Claude credentials file, at its host's path; nil
    /// without a Sessions volume shared.
    var containerClaudeCredentialsFile: URL? {
        guard let share = sessionsContainer?.sessionsShare else { return nil }
        return URL(fileURLWithPath: share.host).appendingPathComponent(".claude/.credentials.json")
    }

    /// Whether the Sessions container is signed in by itself now: its
    /// credentials file there, and the last check said so.
    var containerSignedInByItself: Bool {
        guard let file = containerClaudeCredentialsFile, FileManager.default.fileExists(atPath: file.path) else { return false }
        return containerClaudeSignIn?.signedIn == true
    }

    /// `claude auth status` asked in the Sessions container while it runs
    /// (held `claudeSignedInFresh`, unless `force`): what it said, or nil
    /// when it couldn't be asked (the answer held before stands).
    /// `running`: its state, where the caller has it already (so its
    /// status isn't asked again).
    @discardableResult
    func checkContainerClaudeSignIn(force: Bool = false, running: Bool? = nil) async -> Bool? {
        let now = Date()
        if !force, let held = containerClaudeSignIn, now.timeIntervalSince(held.asked) < Self.claudeSignedInFresh { return held.signedIn }
        guard let container = sessionsContainer, let environment = containerSignInEnvironment() else { return nil }
        let isRunning: Bool
        if let running { isRunning = running } else { isRunning = await container.status().state == .running }
        guard isRunning else { return nil }
        let command = ContainerCommand(arguments: ["claude", "auth", "status"], environment: environment, limit: .seconds(20))
        guard let ran = try? await container.run(command), !ran.stopped else { return nil }
        let signedIn = Self.claudeSignedIn(status: ran.status, printed: ran.text)
        containerClaudeSignIn = (signedIn, now)
        return signedIn
    }

    /// Whether an agent starting in the Sessions container goes without the
    /// placeholder: asked first where its credentials are there but no
    /// answer is held yet (a server just started).
    func containerSignedInForStart() async -> Bool {
        if containerClaudeSignIn == nil, let file = containerClaudeCredentialsFile, FileManager.default.fileExists(atPath: file.path) {
            await checkContainerClaudeSignIn()
        }
        return containerSignedInByItself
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

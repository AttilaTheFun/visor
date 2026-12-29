// Codex's sign-in: a native session's, this computer's own (CodexSignIn), and
// the Sessions container's (docs/containers.md, "Codex's
// sign-in"): one for all the container's Codex sessions, in its Codex
// folder on Sessions (`<Sessions>/.codex/auth.json`), the container's own.
//
// - `/login` in a Codex session placed there runs `codex login
//   --device-auth` in the container (ContainerCodexSignIn): its page and
//   one-time code are told in the session, the person enters the code on
//   that page from any device, and Codex, polling, signs in. Nothing comes
//   back here but whether it did.
// - Refresh ahead (keepCodexSignedIn): every few minutes while the
//   container runs and Codex is signed in there, `visor-agent-host
//   codex-refresh` runs in it, which refreshes the sign-in under Codex's
//   own lock before any session would (CodexRefresh, in the guest). Only
//   its outcome comes back: never a token. A failed refresh is kept and
//   shown in Settings › Sessions Container (`codexSignIn`), and logged.

import Foundation
import Synchronization
import VisorAgent
import VisorProtocol

extension VisorServer {
    /// Where visor-agent-host is in the guest (ContainerEngine.toolsInGuest).
    nonisolated static let agentHostInGuest = "/opt/visor/bin/visor-agent-host"

    /// How often the container's Codex sign-in is looked at.
    nonisolated static let codexRefreshEvery: Duration = .seconds(10 * 60)

    /// How often until it has been asked once: the container starts after the
    /// server does.
    nonisolated static let codexFirstLookEvery: Duration = .seconds(15)

    /// Whether the container has a Codex sign-in that hasn't been asked yet.
    var codexSignInUnasked: Bool { codexSignIn == nil && sessionsContainer != nil && !containerCodexIsSignedOut }

    /// How the container's Codex sign-in stands, as the last refresh said.
    struct CodexSignInState: Equatable, Sendable {
        var outcome: String
        var expires: Double?
        var status: Int?
        var error: String?
        var message: String?
        var at: Date

        /// From `codex-refresh`'s line; nil for anything else.
        init?(line: String, at: Date) {
            guard let json = parseJSON(line), let outcome = json["outcome"].string,
                  ["fresh", "refreshed", "signedOut", "failed"].contains(outcome) else { return nil }
            self.outcome = outcome
            expires = json["expires"].double
            status = json["status"].int
            error = json["error"].string
            message = json["message"].string
            self.at = at
        }

        init(failed message: String, at: Date) {
            outcome = "failed"
            self.message = message
            self.at = at
        }

        /// Nil when it couldn't be told: a refresh that failed for another
        /// reason than the sign-in (no network, say) leaves it as it was.
        var signedIn: Bool? {
            switch outcome {
            case "fresh", "refreshed": true
            case "failed": refused ? false : nil
            default: false
            }
        }

        /// Whether the refresh failed because the sign-in is no good any more.
        private var refused: Bool {
            ["refresh_token_reused", "refresh_token_expired", "refresh_token_invalidated", "invalid_grant", "token_expired"].contains(error ?? "")
        }

        /// What Settings says of a failed refresh: nil when it didn't fail.
        var problem: String? {
            guard outcome == "failed" else { return nil }
            var said = "Codex's sign-in couldn't be refreshed"
            if let status { said += " (HTTP \(status)" + (error.map { ", \($0)" } ?? "") + ")" }
            if let message { said += ": " + message }
            return said + (refused ? ". Send /login in a Codex session in the Sessions container to sign in again."
                : ". Visor tries again in a few minutes.")
        }
    }

    /// The container's Codex sign-in looked at now, refreshed if it's due:
    /// only while the container runs and its Codex folder has a sign-in.
    func refreshContainerCodexSignIn() async {
        guard let container = sessionsContainer, let sessions = container.sharedFolders.first else { return }
        guard FileManager.default.fileExists(atPath: container.onHost(Self.containerCodexFolder(sessions: sessions) + "/auth.json")) else {
            codexSignIn = nil
            return
        }
        guard await container.status().state == .running else { return }
        let command = ContainerCommand(arguments: [Self.agentHostInGuest, "codex-refresh"],
                                       environment: Self.containerCodexEnvironment(sessions: sessions), limit: .seconds(120))
        let now = Date()
        let state: CodexSignInState
        do {
            let ran = try await container.run(command)
            let line = ran.text.split(separator: "\n").last.map(String.init) ?? ""
            state = CodexSignInState(line: line, at: now)
                ?? CodexSignInState(failed: ran.stopped ? "it took too long" : "codex-refresh said nothing it could read (exit \(ran.status))", at: now)
        } catch {
            state = CodexSignInState(failed: (error as? LocalizedError)?.errorDescription ?? "\(error)", at: now)
        }
        if state.outcome == "refreshed" { Self.log("container: Codex's sign-in refreshed ahead of its expiry") }
        if let problem = state.problem, codexSignIn?.problem != problem { Self.log("container: \(problem)") }
        codexSignIn = state
    }

    /// The container's Codex sign-in kept fresh, every few minutes.
    func keepCodexSignedIn() {
        codexRefresh?.cancel()
        codexRefresh = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshContainerCodexSignIn()
                try? await Task.sleep(for: self?.codexSignInUnasked == true ? Self.codexFirstLookEvery : Self.codexRefreshEvery)
            }
        }
    }

    /// `/login` in a Codex session: Codex's device sign-in, `signIn`, its page
    /// and code told in the session; this computer's own, or `inContainer`.
    func followCodexSignIn(_ signIn: any CodexDeviceSignIn, of record: SessionRecord, inContainer: Bool) {
        let place = inContainer ? "in the Sessions container" : "on this computer"
        signIn.onCode = { [weak self, weak record, weak signIn] page, code in
            guard let self, let record, record.signIn === signIn else { return }
            self.tellSignIn(record, Self.codexDeviceNotice(page: page, code: code, inContainer: inContainer))
        }
        signIn.onEnd = { [weak self, weak record, weak signIn] signedIn, said in
            guard let self, let record, record.signIn === signIn else { return }
            record.signIn = nil
            guard signedIn else {
                return self.tellSignIn(record, "The sign-in did not finish" + (said.isEmpty ? "." : ": " + said))
            }
            if inContainer { self.containerCodexLogins += 1 }
            self.tellSignIn(record, "Signed in to Codex \(place). The agent starts afresh on the new sign-in."
                + (inContainer ? "" : " Other Codex sessions here use it from their next start."))
            // In the container, started on it whatever its state: one that
            // failed for want of a sign-in (stopped after its quick ends)
            // too. Here, a stopped agent is left stopped, as Claude's is.
            if !record.info.archived, inContainer || record.info.agentState == .running { self.restartAgent(record) }
            guard inContainer else { return }
            // The other sessions' agents there too, and what waited for it.
            self.moveAgentsOntoContainerAccount()
            self.deliverHeldForSignIn(in: .sessions)
            Task { await self.refreshContainerCodexSignIn() }
        }
        record.signIn = signIn
        Self.log("Codex sign-in for \(record.info.id) started \(place)")
    }

    /// What the session is told of Codex's device sign-in.
    nonisolated static func codexDeviceNotice(page: String, code: String, inContainer: Bool = true) -> String {
        "Sign in to Codex \(inContainer ? "for the Sessions container" : "on this computer"): open \(page) on any device and enter the code \(code). "
            + "It expires in 15 minutes; /login cancel gives it up."
    }
}

/// `codex login --device-auth` in the Sessions container: its page and
/// one-time code found in what it prints, then its end. Nothing is sent to
/// it: Codex polls until the code is entered on the page.
@MainActor
final class ContainerCodexSignIn: CodexDeviceSignIn {
    /// No page waits for a code from here: the code goes the other way.
    var url: String? { nil }
    var onURL: (String) -> Void = { _ in }
    var onEnd: (_ signedIn: Bool, _ said: String) -> Void = { _, _ in }
    /// The page and the one-time code, once printed.
    var onCode: (_ page: String, _ code: String) -> Void = { _, _ in }
    private var told = false

    private final class Shared: Sendable {
        let stopped = Mutex(false)
    }

    private let shared = Shared()

    init(container: any SessionsContainer, environment: [String: String]) {
        let shared = self.shared
        let heard: @Sendable (String) -> Void = { [weak self] said in
            guard let found = CodexSignIn.device(in: said) else { return }
            Task { @MainActor in self?.found(found.page, found.code) }
        }
        let command = ContainerCommand(arguments: ["codex"] + CodexSignIn.arguments, environment: environment,
                                       limit: CodexSignIn.limit, stopping: { shared.stopped.withLock { $0 } }, heard: heard)
        Task { [weak self] in
            let signedIn: Bool, said: String
            do {
                let output = try await container.run(command)
                signedIn = output.status == 0 && !output.stopped
                said = output.stopped ? "it was given up" : ClaudeSignIn.lastLine(output.text)
            } catch {
                signedIn = false
                said = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
            self?.onEnd(signedIn, said)
        }
    }

    private func found(_ page: String, _ code: String) {
        guard !told else { return }
        told = true
        onCode(page, code)
    }

    func submit(_ code: String) {}

    func cancel() {
        shared.stopped.withLock { $0 = true }
    }
}

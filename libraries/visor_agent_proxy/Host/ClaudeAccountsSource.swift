// The Claude accounts as agent-proxy reads them from the server's secrets
// (ClaudeAccounts: `claude/accounts`, and each one's token, `default`'s the
// legacy `claude/oauth-token`), each read again at most once a minute
// (KeptSecret), the active one first; and how they stand written for the
// server to show (ClaudeAccountsReport), names alone.

import Foundation
import Synchronization
import VisorAgentProxy
import VisorServer

/// The accounts, read from the server's secrets.
final class ClaudeAccountsSource: Sendable {
    private let secrets: any SecretStore
    private let index: KeptSecret
    private let tokens = Mutex<[String: KeptSecret]>([:])
    private let every: TimeInterval

    init(secrets: any SecretStore, every: TimeInterval = 60) {
        self.secrets = secrets
        self.every = every
        index = KeptSecret(ClaudeAccounts.indexName, in: secrets, every: every)
    }

    /// `name`'s token as kept now.
    private func token(_ name: String) -> String? {
        let kept = tokens.withLock { tokens in
            if let kept = tokens[name] { return kept }
            let made = KeptSecret(ClaudeAccounts.tokenName(name), in: secrets, every: every)
            tokens[name] = made
            return made
        }
        return kept.value
    }

    /// The accounts with a token, the active one first, and whether to fail over.
    func given() -> ClaudeCredentialPool.Given {
        let accounts = index.value.map(ClaudeAccounts.decoded) ?? ClaudeAccounts()
        let listed = accounts.listed(hasDefault: token(ClaudeAccounts.defaultName) != nil)
        let credentials = ClaudeAccounts.preferredOrder(listed, active: accounts.active).compactMap { name in
            token(name).map { ClaudeCredentialPool.Credential(name: name, token: $0) }
        }
        return ClaudeCredentialPool.Given(credentials: credentials, failover: accounts.failsOver(count: credentials.count))
    }

    /// The pool, its changes written to `report` (in the data folder).
    func pool(report: URL, log: @escaping @Sendable (String) -> Void) -> ClaudeCredentialPool {
        ClaudeCredentialPool(given: { [self] in given() }, log: log, changed: { snapshot in
            Self.report(snapshot).write(to: report)
        })
    }

    /// `snapshot` as the server reads it.
    static func report(_ snapshot: ClaudeCredentialPool.Snapshot) -> ClaudeAccountsReport {
        ClaudeAccountsReport(using: snapshot.using, marks: snapshot.marks.mapValues { marked in
            ClaudeAccountsReport.Mark(state: marked.reason == .limited ? .limited : .failing, until: marked.until.timeIntervalSince1970)
        })
    }
}

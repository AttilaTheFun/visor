// A computer's Sessions container on its page in Settings: its agents'
// Claude accounts (agent-proxy's, which adds the active one's token to their
// requests: docs/containers.md, "Claude's credential"), as `GET
// /api/container` says: each by name, the active one marked, how each
// stands (at its limit, and for how long; failing), with Use This One and
// Remove; Sign In to Claude… (ClaudeCredentialSheet, named) to add one; and,
// with two or more, whether agent-proxy switches to the next at a limit.
// Never a token. A server before 0.73 says only whether one is set: its
// single credential, with Sign In and Sign Out.

import Foundation
import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct ContainerCredentialSection: View {
    var host: AgentServerConnection
    @State private var signingIn = false
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        if let set = host.container?.claudeCredential {
            Section {
                LabeledContent("Claude sign-in") {
                    Text(set ? "Set" : "Not set")
                        .accessibilityIdentifier("container-claude-state")
                }
                if let accounts = host.container?.claudeAccounts {
                    accountRows(accounts)
                } else if set {
                    Button("Sign Out", role: .destructive) { act { try await host.setContainerClaudeCredential(nil) } }
                        .disabled(working)
                        .accessibilityIdentifier("container-claude-sign-out")
                }
                Button(host.container?.claudeAccounts?.isEmpty == false ? "Add a Claude Account…" : "Sign In to Claude…") { signingIn = true }
                    .accessibilityIdentifier("container-sign-in")
                    .sheet(isPresented: $signingIn) { sheet }
                if let problem { Text(problem).font(.footnote).foregroundColor(.red) }
            } header: {
                Text("Sessions Container")
            } footer: {
                Text("The container's agents reach Claude through Visor's agent-proxy, with a token from `claude setup-token` kept on this "
                     + "computer. They never see it; without one, they can't reach Claude."
                     + ((host.container?.claudeAccounts?.count ?? 0) >= 2
                        ? " With automatic switching on, a request refused at the active account's limit goes on with the next, "
                            + "and the active one is used again once its limit resets."
                        : ""))
            }
        }
    }

    /// Each account, then the failover switch with two or more.
    @ViewBuilder private func accountRows(_ accounts: [ClaudeAccountStatus]) -> some View {
        let now = Date().timeIntervalSince1970
        ForEach(accounts) { account in
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(account.name) {
                    Text(Self.state(of: account, now: now))
                        .accessibilityIdentifier("container-claude-account-\(account.name)")
                }
                HStack {
                    if !account.active {
                        Button("Use This One") { act { try await host.chooseContainerClaudeAccount(active: account.name) } }
                            .disabled(working)
                            .accessibilityIdentifier("container-claude-use-\(account.name)")
                    }
                    Spacer()
                    Button("Remove", role: .destructive) { act { try await host.setContainerClaudeAccount(account.name, token: nil) } }
                        .disabled(working)
                        .accessibilityIdentifier("container-claude-remove-\(account.name)")
                }
                .buttonStyle(.borderless)
            }
        }
        if accounts.count >= 2 {
            Toggle("Switch Accounts at a Limit", isOn: Binding(get: { host.container?.claudeFailover ?? true }, set: { on in
                act { try await host.chooseContainerClaudeAccount(failover: on) }
            }))
            .disabled(working)
            .accessibilityIdentifier("container-claude-failover")
        }
    }

    /// The sheet: named for a server with accounts, the next free name offered.
    @ViewBuilder private var sheet: some View {
        let computer = host.record.name.isEmpty ? host.record.address : host.record.name
        if let accounts = host.container?.claudeAccounts {
            ClaudeCredentialSheet(computer: computer, naming: Self.suggestedName(accounts.map(\.name))) { name, token in
                try await host.setContainerClaudeAccount(name, token: token)
            }
        } else {
            ClaudeCredentialSheet(computer: computer) { token in
                try await host.setContainerClaudeCredential(token)
            }
        }
    }

    /// "Active" or "In reserve", and how it stands.
    static func state(of account: ClaudeAccountStatus, now: Double) -> String {
        let role = account.active ? "Active" : account.inUse ? "In use" : "In reserve"
        switch account.state {
        case .ok: return role
        case .limited:
            return role + ", at its limit" + (account.until.map { $0 > now ? " for \(UsageWords.duration($0 - now))" : "" } ?? "")
        case .failing: return role + ", refused by Claude: sign in again"
        }
    }

    /// `default` for the first, then `account-2`, `account-3`, … as free.
    static func suggestedName(_ taken: [String]) -> String {
        if !taken.contains(ClaudeCredential.defaultName) && taken.isEmpty { return ClaudeCredential.defaultName }
        var number = taken.count + 1
        while taken.contains("account-\(number)") { number += 1 }
        return "account-\(number)"
    }

    private func act(_ change: @escaping @MainActor () async throws -> Void) {
        working = true
        problem = nil
        Task {
            do {
                try await change()
            } catch {
                problem = VisorAgentServer.problem(error)
            }
            working = false
        }
    }
}

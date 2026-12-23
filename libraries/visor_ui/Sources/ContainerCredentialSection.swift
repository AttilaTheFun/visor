// A computer's Sessions container on its page in Settings: whether its
// Claude is signed in by itself (docs/containers.md, "Claude's credential"), as
// `GET /api/container` says (`claudeSignedIn`); the sign-in is the
// container's own, made by `/login` in a session placed there. While
// agent-proxy still keeps the old shared token (`claudeCredential`), which
// it puts on the requests of agents not yet signed in, Remove the Old
// Shared Claude Token deletes every account it keeps. Never a token.

import Foundation
import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct ContainerCredentialSection: View {
    var host: AgentServerConnection
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        if let container = host.container, container.enabled || container.claudeCredential == true {
            Section {
                LabeledContent("Claude sign-in") {
                    Text(ContainerClaudeWords.state(container.claudeSignedIn))
                        .accessibilityIdentifier("container-claude-state")
                }
                if container.claudeCredential == true {
                    Button(ContainerClaudeWords.removeOldToken, role: .destructive) { remove() }
                        .disabled(working)
                        .accessibilityIdentifier("container-claude-remove-old")
                }
                if let problem { Text(problem).font(.footnote).foregroundColor(.red) }
            } header: {
                Text("Sessions Container")
            } footer: {
                Text(ContainerClaudeWords.footer(container.claudeSignedIn)
                     + (container.claudeCredential == true ? " " + ContainerClaudeWords.oldTokenNote : ""))
            }
        }
    }

    private func remove() {
        working = true
        problem = nil
        Task {
            do {
                try await host.removeContainerClaudeAccounts()
            } catch {
                problem = VisorAgentServer.problem(error)
            }
            working = false
        }
    }
}

/// What Settings says of a container's Claude sign-in (here and in the Mac
/// app's sections): the Sessions container's, or the `admin` one's.
public enum ContainerClaudeWords {
    /// The row's word for `signedIn`.
    public static func state(_ signedIn: Bool?) -> String {
        switch signedIn {
        case true?: "Signed in"
        case false?: "Not signed in"
        case nil: "Unknown"
        }
    }

    /// What it means, and how to sign in.
    public static func footer(_ signedIn: Bool?, admin: Bool = false) -> String {
        let there = "send /login in a session in the " + (admin ? "admin container." : "Sessions container.")
        return switch signedIn {
        case true?: "The container's agents use its own Claude sign-in. To use another account, " + there
        case false?: "Not signed in: " + there
        case nil: "Unknown while the container is stopped. To sign in, " + there
        }
    }

    /// The button that removes the old shared token.
    public static let removeOldToken = "Remove the Old Shared Claude Token"

    /// What the old token is for, while it's kept.
    public static let oldTokenNote = "Until the container is signed in by itself, agent-proxy puts the old shared token on its "
        + "agents' requests; it stays until it's removed here."
}

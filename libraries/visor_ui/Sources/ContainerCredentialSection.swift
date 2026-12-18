// A computer's Sessions container on its page in Settings: whether its
// Claude is signed in (docs/containers.md, "Claude's sign-in"), as `GET
// /api/container` says (`claudeSignedIn`, `claude auth status` in the
// container). The sign-in is the container's own, made by `/login` in a
// session placed there; nothing of it is set or shown here.

import Foundation
import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct ContainerCredentialSection: View {
    var host: AgentServerConnection

    var body: some View {
        if let container = host.container, container.enabled {
            Section {
                LabeledContent("Claude sign-in") {
                    Text(ContainerClaudeWords.state(container.claudeSignedIn))
                        .accessibilityIdentifier("container-claude-state")
                }
            } header: {
                Text("Sessions Container")
            } footer: {
                Text(ContainerClaudeWords.footer(container.claudeSignedIn))
            }
        }
    }
}

/// What Settings says of the Sessions container's Claude sign-in (here and
/// in the Mac app's section).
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
    public static func footer(_ signedIn: Bool?) -> String {
        switch signedIn {
        case true?: "The container's agents use its own Claude sign-in. To use another account, send /login in a session in the "
            + "Sessions container."
        case false?: "Not signed in: send /login in a session in the Sessions container."
        case nil: "Unknown while the container is stopped. To sign in, send /login in a session in the Sessions container."
        }
    }
}

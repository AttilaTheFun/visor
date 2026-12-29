// The Sessions container's Codex sign-in on Settings, as `GET
// /api/container` says (docs/containers.md, "Codex's sign-in"): signed in or
// not, as the server's last refresh found it, and why its last refresh
// failed when it did, so a failed refresh is seen rather than found when a
// session can't reach Codex. Nothing to show from a server whose container
// doesn't run Codex, or before it has looked.

import SwiftUI
import VisorProtocol

public struct ContainerCodexSignInRow: View {
    let status: ContainerStatus?

    public init(status: ContainerStatus?) {
        self.status = status
    }

    /// Whether there's anything to show: how it stands, or why that isn't known.
    static func shows(_ status: ContainerStatus?) -> Bool {
        guard let status, status.runs("codex") else { return false }
        return status.codexSignedIn != nil || status.codexSignInProblem != nil
    }

    static func state(_ signedIn: Bool?) -> String {
        switch signedIn {
        case true?: "Signed in"
        case false?: "Not signed in"
        case nil: "Couldn’t check"
        }
    }

    public var body: some View {
        if let status, Self.shows(status) {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Codex sign-in") {
                    Text(Self.state(status.codexSignedIn))
                        .accessibilityIdentifier("container-codex-state")
                }
                if let problem = status.codexSignInProblem {
                    Text(problem)
                        .font(.footnote)
                        .foregroundColor(.red)
                        .accessibilityIdentifier("container-codex-problem")
                } else if status.codexSignedIn == false {
                    Text("Send /login in a Codex session in the Sessions container.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}

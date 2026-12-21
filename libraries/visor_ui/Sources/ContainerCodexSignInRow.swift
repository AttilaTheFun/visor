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

    public var body: some View {
        if let status, status.runs("codex"), let signedIn = status.codexSignedIn {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Codex sign-in") {
                    Text(signedIn ? "Signed in" : "Not signed in")
                        .accessibilityIdentifier("container-codex-state")
                }
                if let problem = status.codexSignInProblem {
                    Text(problem)
                        .font(.footnote)
                        .foregroundColor(.red)
                        .accessibilityIdentifier("container-codex-problem")
                } else if !signedIn {
                    Text("Send /login in a Codex session in the Sessions container.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}

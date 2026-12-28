// Settings › Sessions Container's Antigravity: installed there by this
// button alone, with Google's own installer (docs/containers.md,
// "Antigravity"), its version and its sign-in, and removed again, its
// sign-in kept unless that is asked for too.

import SwiftUI
import VisorProtocol

@MainActor
struct AntigravityRow: View {
    var status: ContainerStatus?
    /// `install`, `uninstall` or `forget`, sent to the server.
    var act: (String) -> Void
    var busy: Bool
    @State private var installing = false
    @State private var removing = false

    var body: some View {
        if let status, let antigravity = status.antigravity {
            VStack(alignment: .leading) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Self.words(antigravity)).accessibilityIdentifier("antigravity-state")
                    Spacer()
                    if antigravity.installing {
                        ProgressView().controlSize(.small)
                    } else if antigravity.installed {
                        Button("Remove…") { removing = true }.accessibilityIdentifier("antigravity-remove")
                    } else {
                        Button("Install…") { installing = true }.accessibilityIdentifier("antigravity-install")
                    }
                }
                .disabled(busy || !status.takesSessions)
                if let problem = antigravity.problem {
                    Text(problem).font(.caption).foregroundColor(.red).textSelection(.enabled).accessibilityIdentifier("antigravity-problem")
                }
                Text(antigravity.installed && antigravity.signedIn == false
                     ? "Start an Antigravity session in the Sessions container and send /login to sign in."
                     : "Optional. Google's coding agent, for sessions in the Sessions container. It updates itself.")
                    .font(.caption).foregroundColor(.secondary)
            }
            .confirmationDialog("Install Antigravity?", isPresented: $installing) {
                Button("Install") { act("install") }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This runs Google's installer from antigravity.google in the Sessions container, never on this Mac. Google's terms "
                     + "apply: antigravity.google/terms. Any agent in that container can read Antigravity's sign-in and could change its program.")
            }
            .confirmationDialog("Remove Antigravity?", isPresented: $removing) {
                Button("Remove the Program") { act("uninstall") }
                Button("Remove Its Sign-In and Conversations", role: .destructive) { act("forget") }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removing the program keeps its sign-in and conversations for when it's installed again. Stop its sessions' agents first.")
            }
        }
    }

    static func words(_ antigravity: ContainerAntigravity) -> String {
        if antigravity.installing { return "Antigravity: installing…" }
        guard antigravity.installed else { return "Antigravity: not installed" }
        let signedIn = antigravity.signedIn.map { $0 ? ", signed in" : ", not signed in" } ?? ""
        return "Antigravity" + (antigravity.version.map { " " + $0 } ?? "") + ": installed" + signedIn
    }
}

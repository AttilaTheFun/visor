// Sign In to Claude… for a computer's Sessions container (docs/containers.md,
// "Claude's credential"): the token `claude setup-token` printed, pasted
// here and kept by the computer as its agent-proxy's, which adds it to each
// of the container's requests to api.anthropic.com. Its shape is the
// server's to check; what it says in refusing is shown, the sheet kept open.
// Nothing of it is kept on this device, and the computer never gives it
// back. For a computer with several accounts (0.73 and later), it names
// the one added too, the next free name offered.

import SwiftUI
import VisorClient

@MainActor
public struct ClaudeCredentialSheet: View {
    /// The computer, as the instructions name it.
    let computer: String
    /// The name asked for (nil: none, the computer's single credential).
    let naming: String?
    let save: (_ name: String, _ token: String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var token = ""
    @State private var saving = false
    @State private var problem: String?

    public init(computer: String, save: @escaping (String) async throws -> Void) {
        self.computer = computer
        naming = nil
        self.save = { _, token in try await save(token) }
    }

    /// Asking for the account's name too, `suggested` offered.
    public init(computer: String, naming suggested: String, save: @escaping (_ name: String, _ token: String) async throws -> Void) {
        self.computer = computer
        naming = suggested
        self.save = save
        _name = State(initialValue: suggested)
    }

    public var body: some View {
        NavigationStack {
            Form {
                if naming != nil {
                    Section {
                        TextField("Name", text: $name)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("container-claude-name")
                    } footer: {
                        Text("What this account is called here, as Settings lists it, such as the subscription's owner.")
                    }
                }
                Section {
                    Text("Run `claude setup-token` in Terminal on \(computer), then paste the token here.")
                    PasswordField("Token", text: $token)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("container-claude-token")
                } footer: {
                    Text("The container's agents reach Claude through Visor's agent-proxy, which adds this token to each of their requests. "
                         + "It's kept with the computer's secrets: the container and its agents never see it.")
                }
                if let problem {
                    Section {
                        Text(problem)
                            .foregroundColor(.red)
                            .accessibilityIdentifier("container-claude-error")
                    }
                }
            }
            .insetGroupedForm()
            // Each time it's shown, the name offered then (a sheet's state may outlive its last showing).
            .onAppear { if let naming { name = naming } }
            .navigationTitle("Sign In to Claude")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("container-claude-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Save", action: submit)
                            .disabled(token.trimmed.isEmpty || (naming != nil && name.trimmed.isEmpty))
                            .accessibilityIdentifier("container-claude-save")
                    }
                }
            }
        }
    }

    /// Sent to the computer: the sheet closes once it's kept, or says why not.
    private func submit() {
        saving = true
        problem = nil
        let given = token.trimmed
        let named = name.trimmed
        Task {
            do {
                try await save(named, given)
                token = ""
                saving = false
                dismiss()
            } catch {
                problem = VisorAgentServer.problem(error)
                saving = false
            }
        }
    }
}

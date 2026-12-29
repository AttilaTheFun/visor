// A container's Rosetta, in Settings: whether programs made for Intel run
// in it, and Rosetta's installation where this Mac has none.

import SwiftUI
import VisorContainer
import VisorContainerCore
import VisorProtocol

@MainActor
struct ContainerRosettaRow: View {
    var isOn: Bool
    /// Whether the container that runs has it; nil while none does.
    var running: Bool?
    var admin: Bool
    var send: (ServerControlsChange) -> Void
    @State private var availability = RosettaAvailability.current
    @State private var installing = false
    @State private var problem: String?

    var body: some View {
        Toggle("Run programs made for Intel", isOn: Binding(get: { isOn }, set: { send(.rosetta($0, admin: admin)) }))
            .disabled(availability == .notSupported && !isOn)
            .accessibilityIdentifier(admin ? "admin-container-rosetta" : "container-rosetta")
        Text(Self.note(isOn: isOn, running: running, availability)).font(.caption).foregroundColor(.secondary)
        if isOn, availability == .notInstalled {
            HStack {
                Text("Rosetta isn't installed on this Mac.")
                Spacer()
                Button("Install Rosetta…") { install() }.disabled(installing)
                    .accessibilityIdentifier(admin ? "admin-container-rosetta-install" : "container-rosetta-install")
            }
        }
        if let problem { Text(problem).font(.caption).foregroundColor(.red) }
    }

    private func install() {
        installing = true
        problem = nil
        Task {
            do {
                try await RosettaAvailability.install()
            } catch {
                problem = "Rosetta wasn't installed: \(error.localizedDescription)"
            }
            availability = .current
            installing = false
        }
    }

    static func note(isOn: Bool, running: Bool?, _ availability: RosettaAvailability) -> String {
        if availability == .notSupported { return "This Mac has no Rosetta for Linux, so only programs made for ARM run in the container." }
        let note = "Some build tools come only for Intel. Apple's Rosetta runs them in the container. While this is off, they fail there with "
            + "“Exec format error”."
        guard let running, running != isOn else { return note + " It applies at the container's next start." }
        return note + " The container runs \(running ? "with" : "without") it until its next start."
    }
}

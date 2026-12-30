// A container's image, in Settings: the release's, or another by its
// address, with its registry's user name, key and authority where it isn't a
// public one.

import SwiftUI
import VisorProtocol

@MainActor
struct ContainerImageRow: View {
    var image: ContainerImageSetting
    /// The other container's, which may need the same registry's key.
    var other: ContainerImageSetting
    var admin: Bool
    var send: (ServerControlsChange) -> Void
    @State private var typed = ContainerImageSetting()
    @State private var key = ""
    @State private var keyKept: Bool?
    @State private var problem: String?
    @State private var asking = false
    @State private var open = false

    var body: some View {
        DisclosureGroup("Another image", isExpanded: $open) {
            TextField("Address", text: $typed.address, prompt: Text(verbatim: "registry.example/team/image@sha256:…"))
                .accessibilityIdentifier(name("address"))
            TextField("User name", text: $typed.user, prompt: Text("None, for a public image"))
                .accessibilityIdentifier(name("user"))
            SecureField("Key", text: $key, prompt: Text(keyPrompt))
                .accessibilityIdentifier(name("key"))
            TextField("Certificate authority", text: $typed.authority, prompt: Text("The ones this Mac trusts, or a certificate (PEM)"), axis: .vertical)
                .lineLimit(1...4)
                .accessibilityIdentifier(name("authority"))
            Text("\(admin ? "The admin container" : "The Sessions container") starts from it, in place of the release's image; the other container keeps its own. It must be Linux for arm64, with a shell, git, and the agents you use. "
                 + "Restart takes it at once: it's downloaded and checked first, and if that fails the container runs on as it was. "
                 + "The key is kept in this Mac's keychain and goes only to the image's registry: no agent sees it.")
                .font(.caption).foregroundColor(.secondary)
            if let problem { Text(problem).font(.caption).foregroundColor(.red) }
            HStack {
                Spacer()
                Button("Use This Image") { use() }
                    .disabled(typed.trimmed.address.isEmpty || (typed.trimmed == image && key.isEmpty))
                    .accessibilityIdentifier(name("use"))
                if !image.address.isEmpty {
                    Button("Use the Release's Image") {
                        typed = ContainerImageSetting()
                        key = ""
                        problem = nil
                        asking = true
                    }
                    .accessibilityIdentifier(name("release"))
                }
            }
        }
        .task(id: image) {
            typed = image
            open = open || !image.address.isEmpty
            look()
        }
        .onChange(of: typed.address) { look() }
        .confirmationDialog(typed.address.isEmpty ? "Start on the release's image?" : "Start on this image?", isPresented: $asking) {
            Button(typed.address.isEmpty ? "Use the Release's Image" : "Use This Image") { save() }
            Button("Cancel", role: .cancel) { typed = image }
        } message: {
            Text("At its next start the container runs from a disk of that image: a new, empty one, or the one it had if it ran on that image before.\n\n"
                 + "Not on a new disk: programs and packages agents installed, caches, builds' output, shell history, and other files in the home folder.\n\n"
                 + "Stays: sessions and their threads, checkouts, and the sign-ins of Claude, Codex and Antigravity.\n\n"
                 + "The disk it runs on now is set aside whole. It comes back if you go back to its image, and stays until you delete it here.")
        }
    }

    private func name(_ part: String) -> String { (admin ? "admin-container-image-" : "container-image-") + part }

    private var keyPrompt: String {
        guard ContainerImageAddress(typed.trimmed.address) != nil else { return "None, for a public image" }
        return switch keyKept {
        case true?: "Kept in the keychain"
        case false?: "None, for a public image"
        case nil: "Couldn't check the keychain"
        }
    }

    private func look() {
        keyKept = ContainerImageAddress(typed.trimmed.address).flatMap { ContainerImageKeys.isKept($0.registry) }
    }

    private func use() {
        let new = typed.trimmed
        problem = new.refusal
        guard problem == nil else { return }
        if new.user.isEmpty, !key.isEmpty { problem = "Give the user name the registry takes the key with."; return }
        // The same image: only how it's reached is new, so its disk stays.
        if new.address == image.address { save() } else { asking = true }
    }

    private func save() {
        let new = typed.trimmed
        let before = ContainerImageAddress(image.address)?.registry, after = ContainerImageAddress(new.address)?.registry
        if !key.isEmpty, let after {
            problem = ContainerImageKeys.keep(key, for: after)
            guard problem == nil else { return }
        }
        // A key nothing uses any more isn't kept.
        if let before, before != after || new.user.isEmpty, other.user.isEmpty || ContainerImageAddress(other.address)?.registry != before {
            ContainerImageKeys.forget(before)
        }
        key = ""
        send(.image(new, admin: admin))
        look()
    }
}

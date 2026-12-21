// The Sessions container's Claude sign-in, on a computer's page in Settings
// (docs/containers.md, "Claude's credential"): whether it is signed in, as the
// server says, and how to sign in (`/login` in a session there); and the old
// shared token removed. Nothing to set or paste here.

import IsomerHeadless
import Testing

extension FeatureMapTests {
    @Suite("Sessions container's Claude sign-in")
    struct ContainerCredential {
        /// What the state says: "Signed in", "Not signed in" or "Unknown".
        static func state(_ screen: HeadlessScreen) -> String? {
            screen.elements.first { $0.id == "container-claude-state" }.map { $0.label.isEmpty ? ($0.value ?? "") : $0.label }
        }

        @Test("Computer settings: the Sessions container's Claude sign-in, and /login to sign in")
        func saysWhetherItIsSignedIn() throws {
            let app = try VisorLaunch.fixture("sessions")
            defer { app.quit() }
            try app.screen { FeatureMapNode.sessions.isShown(on: $0) }
            try app.tap("settings")
            try app.tap("settings-computer-Snapshot Mac")
            let page = try app.screen { $0.has(id: "container-claude-state") }
            FeatureMapNode.computer.expectShown(on: page)
            #expect(Self.state(page) == "Signed in", "\(page.summary)")
            #expect(page.shows("/login"), "how to sign in: \(page.summary)")
            #expect(!page.has(id: "container-sign-in"), "no token to paste")
            // The old shared token, kept until it's removed here.
            #expect(page.has(id: "container-claude-remove-old"), "\(page.summary)")
            try app.tap("container-claude-remove-old")
            let removed = try app.screen { !$0.has(id: "container-claude-remove-old") }
            #expect(Self.state(removed) == "Signed in", "\(removed.summary)")
        }
    }
}

// The Sessions container's Claude credential, on a computer's page in
// Settings (docs/containers.md, "Claude's credential"): its state, set or
// not (its presence alone); Sign In to Claude…, a token refused for its
// shape with the sheet still open, then one kept; and Remove. A second
// account, named, made the active one, with failover's switch shown.

import IsomerHeadless
import Testing

extension FeatureMapTests {
    @Suite("Sessions container's Claude credential")
    struct ContainerCredential {
        /// What the state says: "Set" or "Not set".
        static func state(_ screen: HeadlessScreen) -> String? {
            screen.elements.first { $0.id == "container-claude-state" }.map { $0.label.isEmpty ? ($0.value ?? "") : $0.label }
        }

        /// The fixture's computer's page, its credential's state said.
        private func computer() throws -> HeadlessApp {
            let app = try VisorLaunch.fixture("sessions")
            try app.screen { FeatureMapNode.sessions.isShown(on: $0) }
            try app.tap("settings")
            try app.tap("settings-computer-Snapshot Mac")
            try app.screen { $0.has(id: "container-sign-in") }
            return app
        }

        @Test("Computer settings → Sign In to Claude: tap container-sign-in")
        func opensTheSheet() throws {
            let app = try computer()
            defer { app.quit() }
            let page = try app.screen()
            FeatureMapNode.computer.expectShown(on: page)
            #expect(Self.state(page) == "Not set", "\(page.summary)")
            #expect(!page.has(id: "container-claude-remove-default"), "nothing to remove")
            try app.tap("container-sign-in")
            let sheet = try app.screen { FeatureMapNode.claudeSignIn.isShown(on: $0) }
            FeatureMapNode.claudeSignIn.expectShown(on: sheet)
            #expect(sheet.shows("claude setup-token"), "what to run, and where: \(sheet.summary)")
        }

        @Test("Sign In to Claude → Computer settings: type container-claude-token, tap container-claude-save; and Remove")
        func keepsTheCredential() throws {
            let app = try computer()
            defer { app.quit() }
            try app.tap("container-sign-in")
            try app.screen { FeatureMapNode.claudeSignIn.isShown(on: $0) }
            // Not a setup-token's: refused, saying so, the sheet still open.
            try app.type("container-claude-token", "sk-live-not-one")
            try app.tap("container-claude-save")
            let refused = try app.screen { $0.has(id: "container-claude-error") }
            FeatureMapNode.claudeSignIn.expectShown(on: refused)
            #expect(refused.elements.contains { $0.id == "container-claude-error" && $0.label.contains("sk-ant-oat") }
                    || refused.shows("sk-ant-oat"), "\(refused.summary)")
            // One that is: kept, the sheet closed, the state Set.
            try app.type("container-claude-token", "sk-ant-oat01-fixture-token")
            try app.tap("container-claude-save")
            let kept = try app.screen { !FeatureMapNode.claudeSignIn.isShown(on: $0) && Self.state($0) == "Set" }
            #expect(Self.state(kept) == "Set", "\(kept.summary)")
            #expect(!kept.shows("sk-ant-oat01-fixture-token"), "never shown again")
            #expect(Self.account(kept, "default") == "Active", "kept as default: \(kept.summary)")
            // Remove: not set again.
            try app.tap("container-claude-remove-default")
            let out = try app.screen { Self.state($0) == "Not set" }
            #expect(Self.state(out) == "Not set", "\(out.summary)")
        }

        /// What an account's row says: "Active", "In reserve", ….
        static func account(_ screen: HeadlessScreen, _ name: String) -> String? {
            screen.elements.first { $0.id == "container-claude-account-\(name)" }.map { $0.label.isEmpty ? ($0.value ?? "") : $0.label }
        }

        @Test("Computer settings: a second Claude account added, made the active one, failover shown")
        func choosesBetweenAccounts() throws {
            let app = try computer()
            defer { app.quit() }
            try app.tap("container-sign-in")
            try app.screen { FeatureMapNode.claudeSignIn.isShown(on: $0) }
            try app.type("container-claude-token", "sk-ant-oat01-fixture-first")
            try app.tap("container-claude-save")
            try app.screen { Self.account($0, "default") == "Active" }
            #expect(!(try app.screen()).has(id: "container-claude-failover"), "one alone: nothing to switch to")
            try app.tap("container-sign-in")
            let named = try app.screen { FeatureMapNode.claudeSignIn.isShown(on: $0) && $0.has(id: "container-claude-name") }
            #expect(named.has(id: "container-claude-name"), "the second named: \(named.summary)")
            try app.type("container-claude-name", "work")
            try app.type("container-claude-token", "sk-ant-oat01-fixture-second")
            try app.tap("container-claude-save")
            let two = try app.screen { Self.account($0, "work") != nil }
            #expect(Self.account(two, "work") == "In reserve", "\(two.summary)")
            #expect(two.has(id: "container-claude-failover"), "two: failover's switch")
            try app.tap("container-claude-use-work")
            let chosen = try app.screen { Self.account($0, "work") == "Active" }
            #expect(Self.account(chosen, "default") == "In reserve", "\(chosen.summary)")
            #expect(!chosen.shows("sk-ant-oat01-fixture"), "no token shown")
        }
    }
}

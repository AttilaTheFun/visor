// The Mac's Settings window clicked as a person does, through Isomer's
// driver: each pane opened, a switch turned and an MCP server added, then
// Visor started again on the same data, where both are still there. The
// fixture's Mac app serves from its own server, with its data in the
// launcher's home for it, so what is clicked is really kept and read back.

import IsomerHeadless
import Testing

@Suite("The Mac's Settings", .serialized, .enabled(if: !VisorLaunch.headless, "the Mac app's own window"))
struct MacSettingsTests {
    /// The switch by its identifier: a form's on the Mac has no label of its
    /// own, only the text beside it.
    private static let keepMessages = "devices-keep-messages"

    /// Settings, open, once its server answers: the panes that are the
    /// server's say otherwise until then.
    private func settings(fresh: Bool) throws -> HeadlessApp {
        let app = try VisorLaunch.fixture("mac-settings", fresh: fresh)
        try expect(app, "General") { $0.shows("Hide Dock Icon") }
        return app
    }

    /// `pane` chosen in the sidebar, and what is its alone shown.
    @discardableResult
    private func open(_ pane: String, in app: HeadlessApp, showing: String) throws -> HeadlessScreen {
        try app.tap(pane)
        return try expect(app, pane) { $0.element(showing) != nil || $0.texts.contains(showing) }
    }

    @discardableResult
    private func expect(_ app: HeadlessApp, _ what: String, _ shown: (HeadlessScreen) -> Bool) throws -> HeadlessScreen {
        let screen = try app.screen(within: 20, until: shown)
        try #require(shown(screen), "\(what): \(screen.texts.prefix(40)) \(screen.elements.map { "\($0.role) \($0.id ?? $0.label)" })")
        return screen
    }

    @Test func whatIsSetIsThereAfterARelaunch() throws {
        var app = try settings(fresh: true)
        var switched = ""
        do {
            defer { app.quit() }
            try open("Server", in: app, showing: "LAN")
            try open("Containers", in: app, showing: "container-enabled")

            let before = try open("Notifications", in: app, showing: Self.keepMessages).element(Self.keepMessages)?.value
            switched = before == "1" ? "0" : "1"
            try app.set(Self.keepMessages, switched)
            try expect(app, "the switch turned") { $0.element(Self.keepMessages)?.value == switched }

            // An address nothing answers at: added all the same, and said.
            try open("Proxy & MCP Servers", in: app, showing: "entry-new-name")
            try app.type("entry-new-name", "tools")
            try app.type("entry-new-url", "http://127.0.0.1:9/mcp")
            try expect(app, "Add can be pressed") { $0.element("entry-add")?.disabled == false }
            try app.tap("entry-add")
            try expect(app, "the server's row") { $0.element("entry-url-tools")?.value == "http://127.0.0.1:9/mcp" }
        }

        app = try settings(fresh: false)
        defer { app.quit() }
        try open("Notifications", in: app, showing: Self.keepMessages)
        try expect(app, "the switch, kept") { $0.element(Self.keepMessages)?.value == switched }
        try open("Proxy & MCP Servers", in: app, showing: "entry-new-name")
        try expect(app, "the server, kept") { $0.element("entry-url-tools")?.value == "http://127.0.0.1:9/mcp" }

        // And gone once removed.
        try app.tap("entry-remove-tools")
        try expect(app, "the server, removed") { $0.element("entry-url-tools") == nil }
    }
}

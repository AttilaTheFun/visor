// The menu bar's menu (docs/menu-bar-app.md; the pattern Shireworks' and
// Nimbus' share): (a) this Mac's server's status, (b) Containers, (c) the
// windows, (d) Quit, whichever process runs the server, as it says over its
// API.

import ShireworksKit
import SwiftUI

struct VisorMenu: View {
    var local: LocalServer
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ServerStatusLines(local: local)
        Divider()
        // The containers are set up in Settings › Containers until they have a window of their own (docs/menu-bar-app.md, section 4).
        Menu("Containers") {
            Button("Set Up Containers…") {
                handOver()
                SettingsNavigation.shared.open(.containers)
            }
        }
        Divider()
        Button("Open Visor") {
            handOver()
            AppDelegate.show(window: VisorMacApp.mainWindow, with: openWindow)
        }
            .keyboardShortcut("o")
        // Not SettingsLink: it opens the window behind other apps'.
        Button("Settings…") {
            handOver()
            AppDelegate.openSettings()
        }
            .keyboardShortcut(",")
        // Report a Bug…, filed in Visor's repository (Shireworks Kit: in
        // a build with the shared sign-in alone).
        ShakeKitReportButton()
        Divider()
        // Quits: the server in the app ends its agents first (AppDelegate).
        Button("Quit Visor") { local.quitApp() }
            .keyboardShortcut("q")
    }

    /// SwiftUI's ways to the window and Settings, handed to AppKit's side
    /// (AppDelegate): no window has shown since the launch, which shows none,
    /// so the menu is the first view to have them.
    private func handOver() {
        AppDelegate.keep(openWindow: openWindow, openSettings: openSettings)
    }
}

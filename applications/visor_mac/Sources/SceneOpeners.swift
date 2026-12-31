// SwiftUI's own ways to open Visor's window and Settings, handed to the
// app's AppKit code (AppDelegate) by a view that has them: AppKit has no
// other way to a SwiftUI scene. (Sending showSettingsWindow:, as Visor
// Server does, opened nothing at this app's launch on macOS 27.) Nothing
// opens by itself for a server with no password (docs/menu-bar-app.md: no
// setup at launch): the menu's status says so, and Settings sets one. But
// for the proof's clicks in Settings (tests/feature_map_tests/mac), whose
// fixture's screen `mac-settings` is that window: the driver has no way to
// the menu bar.

import SwiftUI
import VisorClient

struct SceneOpeners: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                AppDelegate.keep(openWindow: openWindow, openSettings: openSettings)
                if VisorFixture.screen == "mac-settings" { SettingsNavigation.shared.open(.general) }
            }
    }
}

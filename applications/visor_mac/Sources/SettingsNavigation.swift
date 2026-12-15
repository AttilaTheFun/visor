// Which pane Settings shows (ServerSettingsPane): kept app-wide, so the menu
// can open Settings at one (Containers › Set Up Containers…).

import Observation

@MainActor @Observable
final class SettingsNavigation {
    static let shared = SettingsNavigation()

    enum Pane: String, CaseIterable, Identifiable, Hashable {
        case general, server, pairing, containers, proxy, notifications

        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: "General"
            case .server: "Server"
            case .pairing: "Pairing"
            case .containers: "Containers"
            case .proxy: "Proxy & MCP Servers"
            case .notifications: "Notifications"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .server: "server.rack"
            case .pairing: "qrcode"
            case .containers: "shippingbox"
            case .proxy: "point.3.connected.trianglepath.dotted"
            case .notifications: "bell.badge"
            }
        }
    }

    var pane: Pane = .general

    /// Settings, opened at `pane`.
    func open(_ pane: Pane) {
        self.pane = pane
        AppDelegate.openSettings()
    }
}

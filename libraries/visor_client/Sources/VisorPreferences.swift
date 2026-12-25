// This device's own choices, from Settings: how the app looks, and whether
// it wants notifications at all. Kept in the host's settings (UserDefaults
// on Apple, localStorage on the web). Each computer is told when this
// device wants none, as it registers for pushes and again when that
// changes; the notifications the device makes itself (for a computer that
// sends no pushes) follow the same choice. Which kinds a session tells is
// the session's own (SessionInfo.notificationsOff), switched in its
// inspector.

import Observation
import VisorProtocol
import VisorServices

@MainActor
@Observable
public final class VisorPreferences {
    public static let shared = VisorPreferences()

    /// How the app looks.
    public var appearance: VisorAppearance {
        didSet { VisorHost.settings?.set(key: Self.appearanceKey, value: appearance.rawValue) }
    }
    /// Whether this device wants notifications, from any computer.
    public private(set) var notificationsOn: Bool
    /// Told when `notificationsOn` changes: the store tells each computer again.
    @ObservationIgnored var onMutedChange: (() -> Void)?

    /// In a browser, whether messages and drafts are kept there once the page
    /// is closed: off unless asked. On, they are kept from the next time the
    /// page opens; off, the page removes them and starts again.
    public var keepsMessages: Bool {
        didSet {
            guard keepsMessages != oldValue else { return }
            VisorHost.settings?.set(key: Self.keepsMessagesKey, value: keepsMessages ? "1" : "")
        }
    }

    /// Removes all Visor keeps in this browser; the page starts again.
    public func removeFromBrowser() { VisorHost.settings?.set(key: "host.removeAll", value: "1") }

    static let keepsMessagesKey = "keepMessages"
    static let appearanceKey = "appearance"
    static let notificationsKey = "notifications.on"

    init() {
        let settings = VisorHost.settings
        appearance = VisorAppearance(rawValue: settings?.get(key: Self.appearanceKey) ?? "") ?? .system
        keepsMessages = settings?.get(key: Self.keepsMessagesKey) == "1"
        notificationsOn = settings?.get(key: Self.notificationsKey) != "false"
    }

    /// Turns this device's notifications on or off, and tells the computers.
    public func setNotificationsOn(_ on: Bool) {
        guard notificationsOn != on else { return }
        notificationsOn = on
        VisorHost.settings?.set(key: Self.notificationsKey, value: on ? "true" : "false")
        onMutedChange?()
    }

    /// The kinds `push`'s `pushMuted` says this device has muted: every
    /// one, old servers' "waiting" too, when it wants none; else none.
    var mutedList: [String] { notificationsOn ? [] : PushKind.everyKind }
}

// Visor's application delegate on the Mac: the server's life (started at
// launch, in the app's own process; its agents ended before a quit, as
// Visor Server did, asked over the server's API, and the app exits 0, which
// its launchd agent leaves alone), the client's pushes (the token and the
// notifications), a second instance's word to show the window
// (MacAppInstance), and the Dock icon: a menu bar app first (LSUIElement),
// with the Dock icon only while one of its windows is open, unless Hide Dock
// Icon (Settings, on by default) is off, when it's there throughout
// (docs/menu-bar-app.md).

import AppKit
import SwiftUI
import UserNotifications
import VisorClient
import VisorLaunchAgent
import VisorServices

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // The server runs from launch, whether or not a window or the menu
        // is ever opened, once it has a password. Without one, Settings
        // opens over the window when it shows (SceneOpeners).
        // With Hide Dock Icon off, a regular app from the start: set before anything shows.
        if !Self.hidesDockIcon { NSApp.setActivationPolicy(.regular) }
        LocalServer.shared.launched()
        UNUserNotificationCenter.current().delegate = self
        // Once launched, when AppKit delivers the token to this delegate:
        // asked any earlier, the answer can go nowhere.
        if !VisorFixture.active { NSApplication.shared.registerForRemoteNotifications() }
        // Its updates from Applications, installed by Visor itself through
        // the server's relaunch, which keeps the agents running
        // (VisorUpdates). Without the app group in the Info.plist (a build
        // from the public source; CI's distribution builds stamp it in,
        // tools/signing) or its container, the library does nothing.
        VisorUpdates.start()
        Self.followWindows()
        // At login launchd starts Visor (its agent): macOS's own relaunch of
        // the apps that were open at logout ("Reopen windows when logging
        // back in") would be a second open, taken for a person's, which
        // brings the window up (NCH's check of #537). Not with the agent
        // wanted: launchd's is the one start at login.
        if AppAgentService.wanted, LocalServer.startsAtLoginProblem == nil { NSApp.disableRelaunchOnLogin() }
        // A second instance (opened while this one runs) ends at once and
        // asks for this one's window.
        DistributedNotificationCenter.default().addObserver(forName: MacAppInstance.showWindow, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Self.showMainWindow()
            }
        }
    }

    /// The agents go before the app does: quitting waits for them. The
    /// server is asked to stop as any client asks it (`/api/quit`, at its
    /// socket file): it ends its agents, then ends the app (AppLifecycle,
    /// AppTermination), which exits 0, or, relaunching, has already left
    /// them. Before the hand-back has given the app its server, or with
    /// another server staying, the app quits alone.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard LocalServer.shared.mode == .inApp, !AppTermination.serverEnded else { return .terminateNow }
        AppTermination.pending = true
        Task {
            do {
                try await LocalServer.shared.client.quitServer()
            } catch {
                // Nobody to ask: the app goes as it is.
                NSLog("Visor: the server didn't take /api/quit: %@", VisorAgentServer.problem(error))
                guard AppTermination.pending else { return }
                AppTermination.pending = false
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    /// Ending, as AppKit ends it (Quit Visor, `/api/quit`: an exit of 0,
    /// which the agent's KeepAlive leaves stopped; a crash never comes
    /// here): the Quit's marker, this process's pid, for an update's watch
    /// that follows it (AppAgentJob.quitMarker), which then leaves it
    /// stopped. Only the instance that holds the lock is followed.
    func applicationWillTerminate(_ notification: Notification) {
        guard MacAppInstance.holdsLock, !VisorFixture.active else { return }
        let marker = AppAgentJob.quitMarker(bundleID: MacPlaces.own)
        try? "\(ProcessInfo.processInfo.processIdentifier)\n".write(toFile: marker, atomically: true, encoding: .utf8)
    }

    /// Opened again (from the Finder, the Dock, Spotlight) with no window
    /// showing: Visor's window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Self.showMainWindow() }
        return true
    }

    // MARK: Windows and the Dock icon

    /// SwiftUI's own ways to the window and Settings, as a view last had
    /// them (SceneOpeners).
    private static var openWindow: OpenWindowAction?
    private static var openSettingsAction: OpenSettingsAction?

    static func keep(openWindow: OpenWindowAction, openSettings: OpenSettingsAction) {
        Self.openWindow = openWindow
        openSettingsAction = openSettings
    }

    /// Hide Dock Icon (Settings › General): on unless turned off.
    static let hideDockIconKey = "HideDockIcon"

    static var hidesDockIcon: Bool {
        UserDefaults.standard.object(forKey: hideDockIconKey) as? Bool ?? true
    }

    /// Hide Dock Icon turned on or off: kept, and the Dock icon matched now.
    static func setHidesDockIcon(_ hides: Bool) {
        UserDefaults.standard.set(hides, forKey: hideDockIconKey)
        matchWindows()
    }

    /// The Dock icon while a window of the app's own is open, and the menu
    /// bar alone when the last one closes (with Hide Dock Icon off, the Dock
    /// icon throughout). An app with no Dock icon is not
    /// brought forward by macOS, however it asks (Visor Server 0.30), so a
    /// window is shown with the app a regular one.
    static func followWindows() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.matchWindows() }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            // Which window, by identity alone: the window itself stays on
            // the main actor.
            let closing = (note.object as? NSWindow).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { Self.matchWindows(closing: closing) }
        }
        // The window SwiftUI opens at launch is in front, with the app.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !windows().isEmpty {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate()
            }
        }
    }

    /// The app's own windows that are open: titled ones (the menu bar's
    /// menu is not).
    private static func windows(but closing: ObjectIdentifier? = nil) -> [NSWindow] {
        NSApp.windows.filter { ObjectIdentifier($0) != closing && $0.isVisible && $0.styleMask.contains(.titled) }
    }

    private static func matchWindows(closing: ObjectIdentifier? = nil) {
        let wanted: NSApplication.ActivationPolicy = windows(but: closing).isEmpty && hidesDockIcon ? .accessory : .regular
        if NSApp.activationPolicy() != wanted { NSApp.setActivationPolicy(wanted) }
    }

    /// Visor's window, in front, from AppKit's side (opening Visor again, a
    /// second instance): SwiftUI's own way to it once a view has handed it
    /// over; before then (no window yet since the launch, which shows none),
    /// a `visor://open` link to this app itself, which the window scene
    /// answers (`handlesExternalEvents`) and the store passes over.
    static func showMainWindow() {
        if let open = openWindow { return show(window: VisorMacApp.mainWindow, with: open) }
        NSApp.setActivationPolicy(.regular)
        guard let link = URL(string: "visor://open") else { return }
        NSWorkspace.shared.open([link], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
        NSApp.activate()
    }

    /// A window of the app's, in front of every other app's.
    static func show(window id: String, with openWindow: OpenWindowAction) {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: id)
        NSApp.activate()
    }

    /// Opens Settings in front of every other app's windows, as Visor Server
    /// did: the app a regular one while it is open.
    static func openSettings() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if let open = openSettingsAction {
            open()
        } else {
            // Before any view has shown: the standard action, which SwiftUI's
            // Settings scene answers where it still does.
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
        Task { @MainActor in
            for _ in 0..<40 {
                if let window = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) && $0.isKeyWindow }) {
                    window.orderFrontRegardless()
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            matchWindows()
        }
    }

    // MARK: Pushes

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        // Signed with Developer ID: its token is for APNs's production
        // service (aps-environment production).
        VisorNotificationHandler.shared.didRegister(token: token, platform: "macos", environment: "production",
                                                    topic: Bundle.main.bundleIdentifier ?? "")
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NSLog("Visor: no push token: %@", String(describing: error))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let data = Self.data(of: response.notification)
        await VisorNotificationHandler.shared.didOpen(data)
    }

    /// With the app in front: shown, unless it is about the session on screen.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        let data = Self.data(of: notification)
        return await VisorNotificationHandler.shared.presents(data) ? [.banner, .list, .sound] : []
    }

    /// What a notification carries, as the handler takes it. The system
    /// calls the delegate off the main actor; only this crosses to it.
    nonisolated static func data(of notification: UNNotification) -> [String: String] {
        var data: [String: String] = [:]
        for (key, value) in notification.request.content.userInfo {
            if let key = key as? String, let value = value as? String { data[key] = value }
        }
        return data
    }
}

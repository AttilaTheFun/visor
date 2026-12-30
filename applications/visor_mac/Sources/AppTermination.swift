// How Visor.app ends while its server runs in its own process. A quit of
// the app's (Quit Visor, logging out, another app asking) waits for the
// server to end its agents and containers (AppDelegate.
// applicationShouldTerminate, LocalServer.endServer). One asked of the
// server (`/api/quit`, a relaunch) ends them, or leaves the agents under
// their hosts, and then the app through its lifecycle (AppLifecycle). Both
// may be under way: the server ends once, and the app is answered once. The
// server agent's agents are its own, and the app quits alone.

import AppKit

@MainActor
enum AppTermination {
    /// The server has ended, or been given up on: the app may go.
    static private(set) var serverEnded = false
    /// A quit is waiting on the server (`.terminateLater`).
    static var pending = false
    /// That quit has been answered: the app is on its way.
    private static var answered = false

    /// The server has ended: the quit that waits on it is answered. False
    /// where none does, and the app is to be asked to quit.
    @discardableResult
    static func end() -> Bool {
        serverEnded = true
        guard pending else { return answered }
        pending = false
        answered = true
        NSApplication.shared.reply(toApplicationShouldTerminate: true)
        return true
    }
}

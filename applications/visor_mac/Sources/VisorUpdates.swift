// Visor.app's updates from Shireworks (Shireworks Kit's ShireworksUpdates,
// docs/updates/Updates.md there): it installs them itself. Shireworks quitting it would end every
// session's agent with it, so it answers each offer "install myself"; once
// the verified build is ready, it waits until no session is mid-turn, then
// installs it through the server's own relaunch (`/api/restart {path}`,
// over its socket file: LocalServer), which keeps the agents running under
// their hosts and puts the old build back if the new one doesn't stay up:
// the server is the app's own process, and the app relaunches into the
// build (AppRelauncher: through its launchd agent, watched and rolled
// back), from 0.72.1 the one update path. A rollback the server says is reported to
// Shireworks. The build handed over lies in the app group's container,
// which every member of the group may write: it's installed only as a
// real folder, copied out into Visor's own and that copy checked against
// Visor's identifier, Developer ID and the team the kernel holds this
// process signed for, and by the system's own assessment (HandedOverBuild),
// or not at all, the app
// staying as it is and Shireworks told why. Shireworks offers nothing
// until the app's "Update automatically" is on; a build without the app
// group (one from the public source) does nothing at all.

import Foundation
import Security
import Observation
import ShireworksKit
import VisorServer
import VisorUpdateInstall

@MainActor
enum VisorUpdates {
    /// How often an install waiting for a quiet moment looks again.
    static let quietCheck: Duration = .seconds(30)
    /// The longest an install waits for the sessions whose turn it would
    /// cut: past it, it goes ahead, and each of them picks its turn up with
    /// the restart's nudge when the server is back.
    static let quietCeiling: TimeInterval = 30 * 60

    /// At launch, after the server has started: the handler and the install
    /// hook, which win over Shireworks Kit's update sheet; then the kit
    /// started (the build this is written for Shireworks, and crashes
    /// caught), here and not only by the window's `.shireworks()`, as a
    /// menu bar app's window may never open; and, when the server says an
    /// update didn't stay up and was rolled back (its relauncher's word, or
    /// the server agent's watch's), that, once.
    static func start() {
        // A copy staged for an install before is done with: the install
        // relaunched into it, or failed.
        try? FileManager.default.removeItem(at: staging)
        AppUpdates.register(autoUpdate: { _ in .installMyself })
        AppUpdates.register(install: { offer in await install(offer) })
        ShireworksKit.start()
        Task { await reportRollback() }
    }

    /// The last rollback the server said, reported to Shireworks: kept, so
    /// the server agent, which outlives the app, isn't reported at each of
    /// its launches.
    private static let reportedKey = "visor.rollbackReported"

    /// The server's word of a rollback, once it is known which process
    /// serves and it has answered.
    static func reportRollback() async {
        for _ in 0..<60 {
            if LocalServer.shared.controls != nil { break }
            try? await Task.sleep(for: .seconds(2))
        }
        guard let note = LocalServer.shared.controls?.updateNotice, note.contains("did not stay up") else { return }
        guard UserDefaults.standard.string(forKey: reportedKey) != note else { return }
        UserDefaults.standard.set(note, forKey: reportedKey)
        await AppUpdates.installFailed(note)
    }

    /// The team this process is signed for, from its own entitlements as
    /// the kernel holds them (`com.apple.developer.team-identifier`, or
    /// `com.apple.application-identifier`'s prefix), never a bundle on
    /// disk (as Visor Disk Utility's, #510); nil when it has none (ad hoc).
    static func runningTeam() -> String? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        if let team = SecTaskCopyValueForEntitlement(task, "com.apple.developer.team-identifier" as CFString, nil) as? String,
           HandedOverBuild.isTeam(team) {
            return team
        }
        guard let identifier = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String,
              let prefix = identifier.split(separator: ".").first.map(String.init), HandedOverBuild.isTeam(prefix) else { return nil }
        return prefix
    }

    /// Where a handed-over build is copied to be checked and installed:
    /// Visor's own temporary folder (on the Visor volume, emptied at each
    /// start), else this user's.
    static var staging: URL {
        (MacPlaces.folders.temporary ?? FileManager.default.temporaryDirectory).appendingPathComponent("update", isDirectory: true)
    }

    /// The verified build, installed once no session is mid-turn: from its
    /// copy in `staging`, once that has passed its checks (HandedOverBuild).
    static func install(_ offer: UpdateOffer) async {
        guard let bundle = offer.bundle else {
            await AppUpdates.installFailed("Shireworks handed over no build")
            return
        }
        // Until it's known which process serves.
        while LocalServer.shared.mode == .handingBack {
            try? await Task.sleep(for: .seconds(2))
        }
        // Only for the sessions whose turn a relaunch would cut (in a
        // container, or on the old host path): a native agent under
        // agent-wrapper goes on, and redials. At most `quietCeiling`, then
        // it goes ahead. The wait is said in the menu bar and Settings and, as
        // it begins and as it ends, in the server's log.
        let since = Date(), until = since.addingTimeInterval(quietCeiling)
        var log = UpdateWaitLog(version: offer.version, since: since, until: until)
        while true {
            let waiting = await LocalServer.shared.turnsAtRisk()
            if waiting.isEmpty || Date() >= until {
                ServerPlatform.current.log(log.ended(at: Date(), stillWorking: waiting.count))
                break
            }
            if let line = log.waiting(for: waiting.count) { ServerPlatform.current.log(line) }
            UpdateWait.shared.waiting(version: offer.version, since: since, until: until, for: waiting)
            try? await Task.sleep(for: quietCheck)
        }
        UpdateWait.shared.done()
        // Just before it's installed: copied out of the group's container
        // and checked, or refused, this build staying.
        let checked = HandedOverBuild(run: HandedOverBuild.processes)
        let path: String
        switch await checked.stage(bundle.path, in: staging.path, team: runningTeam()) {
        case .ready(let staged):
            path = staged
        case .refused(let why):
            await AppUpdates.installFailed(why)
            return
        }
        await AppUpdates.installing()
        // Every session that was running is carried on (none is mid-turn).
        // Refused while an earlier relaunch is still watched (a Restart
        // Server just before): asked again until that watch ends, not
        // failed.
        if let problem = await UpdateRelaunch.run(attempt: { await LocalServer.shared.install(path) }) {
            await AppUpdates.installFailed(problem)
        }
    }
}

/// An update waiting for sessions to finish their turns, as the menu bar and
/// Settings say it: which version, since and until when, and for which
/// sessions. Nil while nothing waits.
@MainActor
@Observable
final class UpdateWait {
    static let shared = UpdateWait()

    struct Waiting: Equatable {
        var version: String
        var since: Date
        var until: Date
        var sessions: [String]
    }

    private(set) var current: Waiting?

    func waiting(version: String, since: Date, until: Date, for sessions: [String]) {
        current = Waiting(version: version, since: since, until: until, sessions: sessions)
    }

    func done() { current = nil }

    /// "Update 0.80.1 waits for 3 sessions to finish their turns (Manager,
    /// …), installing by 21:40 at the latest."
    var said: String? {
        guard let current else { return nil }
        let count = current.sessions.count
        let names = current.sessions.prefix(3).joined(separator: ", ") + (count > 3 ? ", …" : "")
        let format = DateFormatter()
        format.timeStyle = .short
        return "Update \(current.version) waits for \(count == 1 ? "1 session" : "\(count) sessions") to finish \(count == 1 ? "its turn" : "their turns") "
            + "(\(names)), installing by \(format.string(from: current.until)) at the latest."
    }
}

// The menu's status (docs/menu-bar-app.md, section (a)): lines of text, never
// actions, from this Mac's server's API at its socket file (LocalServer):
// whether it serves and on which port, and how many sessions run natively, in
// the admin container and in the Sessions container. What the menu held
// before (the connection codes, the password, the sessions, the admin token
// and signing keys) is Settings'.

import SwiftUI
import VisorClient
import VisorProtocol

struct ServerStatusLines: View {
    var local: LocalServer

    var body: some View {
        Group {
            if let note = local.note { Text(note) }
            if local.mode == .handingBack {
                Text("Starting this Mac's server…")
            } else if local.mode == .waitingForVolume {
                // Its note says it all: no server yet.
            } else if let controls = local.controls {
                if !controls.hasPassword {
                    Text("Not serving: no password (Settings…)")
                } else {
                    Text(controls.listening ? "Serving on port \(String(controls.port))" : "Not listening on port \(String(controls.port))")
                }
                if let error = controls.lastError { Text(error) }
                if let notice = controls.updateNotice { Text(notice) }
                // An update waiting for sessions to finish their turns.
                if let wait = UpdateWait.shared.said {
                    Text(wait)
                    Button("Don't Install the Update Now") { UpdateWait.shared.callOff() }
                }
                let counts = Self.counts(local.sessions)
                Text(Self.count(counts.native, "native session"))
                Text(Self.count(counts.admin, "admin container session"))
                Text(Self.count(counts.container, "container session"))
            } else {
                Text("This Mac's server isn't answering")
                if let unreachable = local.unreachable { Text(unreachable) }
            }
        }
        .task { await local.refresh() }
    }

    /// The sessions running (not archived or ended), by where their agents
    /// run: this Mac, the admin container, or the Sessions container (a
    /// runner's are none of these).
    static func counts(_ sessions: [SessionInfo]) -> (native: Int, admin: Int, container: Int) {
        var counts = (native: 0, admin: 0, container: 0)
        for session in sessions where !session.archived && !session.ended {
            switch session.placement {
            case .container where session.adminContainer == true: counts.admin += 1
            case .container: counts.container += 1
            case .host, nil: counts.native += 1
            case .runner: break
            }
        }
        return counts
    }

    static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }
}

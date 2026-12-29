// A container's restart that waits until none of its sessions works
// (docs/containers.md, "Restarting when idle"), in its Settings: who still
// works, Cancel and Restart Now; or why it gave up, and Try Again.

import Foundation
import SwiftUI
import VisorProtocol

@MainActor
struct ContainerIdleRestartRow: View {
    var status: ContainerStatus?
    var admin: Bool
    var busy: Bool
    var now: () -> Void
    var cancel: () -> Void
    var again: () -> Void

    var body: some View {
        if let restart = status?.idleRestart, let words = Self.words(restart) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading) {
                    Text(words.title).accessibilityIdentifier(admin ? "admin-container-idle-restart" : "container-idle-restart")
                    Text(words.detail).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                }
                Spacer()
                switch restart.phase {
                case .waiting:
                    Button("Restart Now", action: now)
                        .help("At once: what the sessions above are doing is interrupted. They're told, and go on with it afterwards.")
                    Button("Cancel", action: cancel)
                case .gaveUp:
                    if status?.state == .running { Button("Try Again", action: again) }
                    Button("OK", action: cancel)
                case .restarting: EmptyView()
                }
            }
            .disabled(busy)
        }
    }

    nonisolated static func words(_ restart: ContainerIdleRestart, time: (Double) -> String = clock) -> (title: String, detail: String)? {
        switch restart.phase {
        case .waiting:
            let count = restart.working.count
            let title = count == 0 ? "Restarts now that no session works" : "Restarts when \(count == 1 ? "1 session has" : "\(count) sessions have") finished"
            let names = restart.working.map { "\($0.name) (\($0.what))" }.joined(separator: ", ")
            let held = restart.held == 0 ? "" : " Messages wait in \(restart.held == 1 ? "1 session" : "\(restart.held) sessions")."
            return (title, (names.isEmpty ? "" : "Waiting for \(names). ") + "The others start nothing new until then. If it can't restart by "
                + "\(time(restart.until)), it gives up and they go on.\(held)")
        case .restarting: return ("Restarting", "None of its sessions works. What was sent to them goes over once it's back.")
        case .gaveUp: return ("It wasn't restarted", (restart.why ?? "").prefix(1).uppercased() + (restart.why ?? "").dropFirst())
        }
    }

    nonisolated static func clock(_ time: Double) -> String { Date(timeIntervalSince1970: time).formatted(date: .omitted, time: .shortened) }
}

// The most memory each of a container's sessions may use, in Settings.

import SwiftUI
import VisorProtocol

@MainActor
struct ContainerSessionMemoryRow: View {
    /// As set: nil for the default, 0 for no limit.
    var gib: Int?
    var limits: ServerControls.ContainerLimits
    /// What the container has, or would start with.
    var memoryGiB: Int
    var admin: Bool
    var send: (ServerControlsChange) -> Void

    var body: some View {
        if let normal = limits.defaultSessionMemoryGiB {
            Picker("Memory for each session", selection: Binding(get: { gib ?? normal }, set: { picked in
                send(.sessionMemory(picked == normal ? .byDefault : .to(picked), admin: admin))
            })) {
                Text("No limit").tag(0)
                ForEach(Self.choices(normal, set: gib), id: \.self) { gib in
                    Text(gib == normal ? "Default (\(gib) GiB)" : "\(gib) GiB").tag(gib)
                }
            }
            .accessibilityIdentifier(admin ? "admin-container-session-memory" : "container-session-memory")
            Text("It counts everything a session runs, and its files in /dev/shm. A session that goes over has its largest process ended, "
                 + "and its chat says which. It applies at once.")
                .font(.caption).foregroundColor(.secondary)
            if let unreachable = ServerControls.ContainerLimits.unreachable(sessionMemoryGiB: gib ?? normal, in: memoryGiB) {
                Text(unreachable).font(.caption).foregroundColor(.orange)
            }
        }
    }

    /// The sizes offered, with the default and what's set.
    static func choices(_ normal: Int, set: Int?) -> [Int] {
        Set([4, 8, 12, 16, 24, 32, 48, 64, 96, 128, normal, set ?? normal]).filter { $0 > 0 }.sorted()
    }
}

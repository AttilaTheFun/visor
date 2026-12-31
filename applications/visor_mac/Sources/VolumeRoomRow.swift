// Settings' warning while Visor's volume is nearly full, with what takes the
// most of it. Nothing is shown while there's room.

import SwiftUI
import VisorContainerCore

@MainActor
struct VolumeRoomRow: View {
    @State private var room: VolumeRoom?

    var body: some View {
        Group {
            if let room {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    VStack(alignment: .leading) {
                        Text(room.left)
                        Text([room.largest(6), room.rest, room.advice].compactMap { $0 }.joined(separator: " "))
                            .font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("volume-room")
            }
        }
        .task {
            // While Settings is open: what was deleted there may have made room.
            while !Task.isCancelled {
                room = Self.look()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// As the hourly look left it, with what's free now.
    private static func look() -> VolumeRoom? {
        guard var room = VolumeRoom.kept(at: MacVolumeRoom.file) else { return nil }
        if let now = VolumeRoom.space(at: MacVolumeRoom.file.deletingLastPathComponent()) { (room.free, room.total) = now }
        return room.isWellAgain ? nil : room
    }
}

// The server's admin placements and their trail (docs/containers.md,
// "Admin sessions"): each session moved into the admin container, as its
// placement stands, kept in the data folder's `admin.json` (rewritten whole
// at each change), and every step appended to `admin-audit.jsonl`, one JSON
// object a line, never rewritten or trimmed by Visor. The moves are
// VisorServer+AdminPlacements'.

import Foundation
import VisorProtocol

@MainActor
package final class AdminPlacements {
    /// Where the requests are kept, and the trail.
    let file: URL
    let trail: URL
    /// Every placement kept, oldest first.
    private(set) var placements: [AdminPlacement] = []
    /// The expiry watch: one task, sleeping until the first placement ends.
    var expiry: Task<Void, Never>?

    /// How many ended placements are kept in `admin.json` (the trail keeps
    /// every step whatever this says).
    static let endedKept = 200

    init(folder: URL) {
        file = folder.appendingPathComponent("admin.json", isDirectory: false)
        trail = folder.appendingPathComponent("admin-audit.jsonl", isDirectory: false)
        // 0.79's requests in the same file read as none: nothing was ever
        // approved there (its approve route answered 403).
        if let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode([AdminPlacement].self, from: data) {
            placements = kept
        }
    }

    /// The placement `id`.
    func placement(_ id: String) -> AdminPlacement? { placements.first { $0.id == id } }

    /// `session`'s placement while it's in the admin container.
    func active(for session: String) -> AdminPlacement? { placements.last { $0.session == session && $0.isActive } }

    /// The sessions in the admin container now.
    var inside: [AdminPlacement] { placements.filter(\.isActive) }

    /// `placement` kept (in place of the one with its id), and the file
    /// written.
    func keep(_ placement: AdminPlacement) {
        if let index = placements.firstIndex(where: { $0.id == placement.id }) {
            placements[index] = placement
        } else {
            placements.append(placement)
        }
        // The ended ones beyond the most kept go first, oldest first.
        let ended = placements.filter { !$0.isActive }
        if ended.count > Self.endedKept {
            let dropped = Set(ended.prefix(ended.count - Self.endedKept).map(\.id))
            placements.removeAll { dropped.contains($0.id) }
        }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(placements) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// A step appended to the trail.
    func record(_ entry: AdminAuditEntry) {
        guard let data = try? JSONEncoder().encode(entry) else { return }
        let line = data + Data([0x0A])
        let manager = FileManager.default
        if !manager.fileExists(atPath: trail.path) {
            try? manager.createDirectory(at: trail.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = manager.createFile(atPath: trail.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: trail) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    /// The trail's last `count` steps, oldest first.
    func recent(_ count: Int) -> [AdminAuditEntry] {
        guard let text = try? String(contentsOf: trail, encoding: .utf8) else { return [] }
        let lines = text.split(separator: "\n").suffix(max(0, count))
        return lines.compactMap { try? JSONDecoder().decode(AdminAuditEntry.self, from: Data($0.utf8)) }
    }
}

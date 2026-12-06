// The server's admin requests and their trail (docs/containers.md, "Admin
// sessions"): each request as it stands, kept in the data folder's
// `admin.json` (rewritten whole at each change), and every step appended to
// `admin-audit.jsonl`, one JSON object a line, never rewritten or trimmed by
// Visor. What's in them is the server's to decide: the routes and the
// agent's tool are in VisorServer+AdminApprovals.

import Foundation
import VisorProtocol

@MainActor
package final class AdminApprovals {
    /// Where the requests are kept, and the trail.
    let file: URL
    let trail: URL
    /// Every request kept, oldest first.
    private(set) var requests: [AdminRequest] = []
    /// The expiry watch: one task, sleeping until the first approval ends.
    var expiry: Task<Void, Never>?

    /// How many ended requests are kept in `admin.json` (the trail keeps
    /// every step whatever this says).
    static let endedKept = 200

    init(folder: URL) {
        file = folder.appendingPathComponent("admin.json", isDirectory: false)
        trail = folder.appendingPathComponent("admin-audit.jsonl", isDirectory: false)
        if let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode([AdminRequest].self, from: data) {
            requests = kept
        }
    }

    /// The request `id`.
    func request(_ id: String) -> AdminRequest? { requests.first { $0.id == id } }

    /// `session`'s pending or approved request, if it has one.
    func active(for session: String) -> AdminRequest? { requests.last { $0.session == session && $0.isActive } }

    /// The approved ones.
    var approved: [AdminRequest] { requests.filter { $0.state == .approved } }

    /// `request` kept (in place of the one with its id), and the file
    /// written.
    func keep(_ request: AdminRequest) {
        if let index = requests.firstIndex(where: { $0.id == request.id }) {
            requests[index] = request
        } else {
            requests.append(request)
        }
        // The ended ones beyond the most kept go first, oldest first.
        let ended = requests.filter { !$0.isActive }
        if ended.count > Self.endedKept {
            let dropped = Set(ended.prefix(ended.count - Self.endedKept).map(\.id))
            requests.removeAll { dropped.contains($0.id) }
        }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(requests) else { return }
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

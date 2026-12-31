// The admin trail's file (docs/containers.md, "Admin sessions"):
// `admin-audit.jsonl`, one JSON object a line, only ever appended to. What is
// shown of it is each group's last steps: tool calls come by the hundred a
// day, and the moves, switches and files among them are what the owner looks
// for. The file is read once, from its end, and only as far as it takes to
// fill every group; the steps recorded after that are kept as they come.

import Foundation
import VisorProtocol

@MainActor
final class AdminTrail {
    let file: URL

    /// The steps counted together: each kind of call by itself, and all the rest.
    enum Group: CaseIterable {
        case github, nimbus, tools, rest

        init(_ event: AdminAuditEntry.Event) {
            self = switch event {
            case .githubWrite: .github
            case .nimbusCall: .nimbus
            case .toolCall: .tools
            default: .rest
            }
        }

        /// The most of its steps kept to show.
        var most: Int { self == .rest ? 200 : 50 }
    }

    /// The last steps of each group, oldest first, with their places in the
    /// file's order; nil until first asked for.
    private var last: [Group: [(place: Int, entry: AdminAuditEntry)]]?
    /// How many lines have been decoded, for a test.
    private(set) var decoded = 0

    init(file: URL) { self.file = file }

    /// A step appended.
    func record(_ entry: AdminAuditEntry) {
        guard let data = try? JSONEncoder().encode(entry) else { return }
        let line = data + Data([0x0A])
        let manager = FileManager.default
        if !manager.fileExists(atPath: file.path) {
            try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        guard (try? handle.seekToEnd()) != nil, (try? handle.write(contentsOf: line)) != nil, var last else { return }
        let group = Group(entry.event), place = (last.values.compactMap { $0.last?.place }.max() ?? 0) + 1
        last[group, default: []].append((place, entry))
        if last[group, default: []].count > group.most { last[group]?.removeFirst() }
        self.last = last
    }

    /// The last steps of each group, `count` of each at the most, in the order they were made.
    func recent(_ count: Int = .max) -> [AdminAuditEntry] {
        let last = last ?? read()
        self.last = last
        return last.values.flatMap { $0.suffix(max(0, count)) }.sorted { $0.place < $1.place }.map(\.entry)
    }

    /// Each group's last steps from the file, read from its end a piece at a time.
    private func read(piece: UInt64 = 1 << 20) -> [Group: [(place: Int, entry: AdminAuditEntry)]] {
        var found: [Group: [(place: Int, entry: AdminAuditEntry)]] = [:]
        guard let handle = try? FileHandle(forReadingFrom: file), var start = try? handle.seekToEnd() else { return found }
        defer { try? handle.close() }
        var place = 0
        // The start of a line whose rest was in the piece after.
        var rest = Data()
        while start > 0, Group.allCases.contains(where: { found[$0, default: []].count < $0.most }) {
            let length = min(piece, start)
            start -= length
            guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.read(upToCount: Int(length)), data.count == Int(length) else { break }
            var lines = (data + rest).split(separator: 0x0A, omittingEmptySubsequences: false)
            rest = start > 0 ? Data(lines.removeFirst()) : Data()
            for line in lines.reversed() where !line.isEmpty {
                // Its group from its bytes: a call beyond those shown isn't worth decoding.
                if let group = Self.calls.first(where: { line.range(of: $0.mark) != nil })?.group, found[group, default: []].count >= group.most { continue }
                decoded += 1
                guard let entry = try? JSONDecoder().decode(AdminAuditEntry.self, from: Data(line)) else { continue }
                let group = Group(entry.event)
                guard found[group, default: []].count < group.most else { continue }
                place -= 1
                found[group, default: []].append((place, entry))
            }
        }
        return found.mapValues { $0.reversed() }
    }

    /// How a line of each kind of call has its event. (Inside a detail its quotes would be escaped.)
    private static let calls: [(mark: Data, group: Group)] = [AdminAuditEntry.Event.githubWrite, .nimbusCall, .toolCall].map {
        (Data("\"event\":\"\($0.rawValue)\"".utf8), Group($0))
    }
}

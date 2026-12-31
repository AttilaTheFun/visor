// What Visor's volume has left, and what takes the most of it: said to the
// owner, once, when it runs low (VolumeRoomWatch), and shown in Settings
// while it lasts.

import Foundation

public struct VolumeRoom: Codable, Equatable, Sendable {
    /// Something on the volume and what it takes, at most: disks made from
    /// one another share blocks, which each counts.
    public struct Part: Codable, Equatable, Sendable {
        public var name: String
        public var bytes: Int
        /// How a person can delete it in Settings; nil: not there.
        public var removal: Removal?

        public init(name: String, bytes: Int, removal: Removal? = nil) {
            self.name = name
            self.bytes = bytes
            self.removal = removal
        }
    }

    public enum Removal: String, Codable, Sendable {
        /// It can be fetched again: nothing is lost with it.
        case fetchedAgain
        /// It may hold the only copy of someone's files.
        case mayBeOnlyCopy
    }

    public var free: Int
    public var total: Int
    /// The largest first.
    public var parts: [Part]
    /// In use when the parts were measured, and in none of them.
    public var unlisted: Int
    public var measured: Date

    public init(free: Int, total: Int, parts: [Part] = [], unlisted: Int = 0, measured: Date = Date()) {
        self.free = free
        self.total = total
        self.unlisted = max(0, unlisted)
        self.parts = parts.filter { $0.bytes > 0 }.sorted { ($0.bytes, $1.name) > ($1.bytes, $0.name) }
        self.measured = measured
    }

    /// Low under a tenth; no longer once it's over 12 %, so a volume that
    /// stays about there isn't said again and again.
    public var isLow: Bool { free * 10 < total }
    public var isWellAgain: Bool { free * 100 > total * 12 }

    /// How much is left, and what that means.
    public var left: String {
        "Visor's volume is nearly full: \(Self.said(free)) of \(Self.said(total)) free. When it's full, the containers and their agents fail."
    }

    /// Its `count` largest parts, in words; nil where none was measured.
    public func largest(_ count: Int) -> String? {
        guard !parts.isEmpty else { return nil }
        return "The most is taken by " + parts.prefix(count).map { "\($0.name) (up to \(Self.said($0.bytes)))" }.joined(separator: ", ") + "."
    }

    /// What can go in Settings; nil where nothing can.
    public var advice: String? {
        func names(_ removal: Removal) -> String? {
            let names = parts.filter { $0.removal == removal }.map(\.name)
            return names.isEmpty ? nil : names.joined(separator: " and ")
        }
        let ways = [names(.fetchedAgain).map { "clear \($0), which can be fetched again" },
                    names(.mayBeOnlyCopy).map { "delete \($0) if you no longer need what's on them: it may be the only copy" }].compactMap { $0 }
        return ways.isEmpty ? nil : "In Visor's Settings, under the containers, you can " + ways.joined(separator: ", and ") + "."
    }

    /// What's in use beyond the parts, where it's much; nil otherwise.
    public var rest: String? {
        guard unlisted * 50 > total else { return nil }
        return "Another \(Self.said(unlisted)) is in use and not listed: snapshots, files Visor can't read, or other volumes that share this disk."
    }

    /// All of it, for a push.
    public var words: String { [left, largest(3), advice].compactMap { $0 }.joined(separator: " ") }

    public static func said(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    /// What a volume has left now; nil when it can't be told.
    public static func space(at volume: URL) -> (free: Int, total: Int)? {
        guard let said = try? FileManager.default.attributesOfFileSystem(forPath: volume.path),
              let free = (said[.systemFreeSize] as? NSNumber)?.intValue, let total = (said[.systemSize] as? NSNumber)?.intValue, total > 0 else { return nil }
        return (free, total)
    }

    /// As the watch last kept it, while it's low; nil otherwise.
    public static func kept(at file: URL) -> VolumeRoom? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: file)).flatMap { try? decoder.decode(VolumeRoom.self, from: $0) }
    }

    func write(to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}

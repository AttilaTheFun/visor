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
        /// A person can delete it in Settings, and nothing in use goes with it.
        public var deletable: Bool

        public init(name: String, bytes: Int, deletable: Bool = false) {
            self.name = name
            self.bytes = bytes
            self.deletable = deletable
        }
    }

    public var free: Int
    public var total: Int
    /// The largest first.
    public var parts: [Part]
    public var measured: Date

    public init(free: Int, total: Int, parts: [Part] = [], measured: Date = Date()) {
        self.free = free
        self.total = total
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
        let names = parts.filter(\.deletable).map(\.name)
        return names.isEmpty ? nil : "You can delete \(names.joined(separator: " and ")) in Visor's Settings, under Sessions Container and Admin Container."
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

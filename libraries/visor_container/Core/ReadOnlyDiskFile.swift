// A read-only disk's file on this Mac: its SHA-256 (read whole) and its
// identity (size, inode and change time, read cheaply). The server reads
// both when a person adds a disk; the engine reads the identity at each
// start, to tell a changed file without reading the whole thing again.

import Foundation
import VisorProtocol

public enum ReadOnlyDiskFile {
    /// A file's size, inode and change time, as a stat gives them.
    public struct Identity: Equatable, Sendable {
        public var size: UInt64
        public var inode: UInt64
        public var changedAt: Double

        public init(size: UInt64, inode: UInt64, changedAt: Double) {
            self.size = size
            self.inode = inode
            self.changedAt = changedAt
        }
    }

    /// The file's identity; throws when it can't be read.
    public static func identity(path: String) throws -> Identity {
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let changedAt = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return Identity(size: size, inode: inode, changedAt: changedAt)
    }

    /// The file's SHA-256, lowercase hex (reads the whole file).
    public static func sha256(path: String) throws -> String {
        try FileDigest.sha256(of: URL(fileURLWithPath: path))
    }

    /// Whether two change times are the same, give or take a second (a
    /// file system's resolution).
    static func sameTime(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1 }

    /// Why a disk's file differs from when it was added (gone, or its size,
    /// inode or change time changed); nil when it's as it was. Reads only the
    /// identity, never the whole file.
    public static func changed(_ disk: ContainerReadOnlyDisk) -> String? {
        guard let now = try? identity(path: disk.path) else {
            return "its file isn't on this Mac any more"
        }
        if now.size != disk.size || now.inode != disk.inode || !sameTime(now.changedAt, disk.changedAt) {
            return "its file changed since it was added"
        }
        return nil
    }
}

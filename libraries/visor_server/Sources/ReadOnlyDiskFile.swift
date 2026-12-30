// Reading a read-only disk's file on this Mac, for the add and Check Again
// routes (VisorServer+ContainerReadOnlyDisks): its SHA-256 (read whole) and
// its identity (size, inode and change time, read cheaply). The engine has
// its own copy of the identity read (VisorContainerCore.ReadOnlyDiskFile),
// which it uses at a start to tell a changed file; the two agree on what a
// file's identity is.

import Crypto
import Foundation

enum ReadOnlyDiskFile {
    struct Identity: Equatable {
        var size: UInt64
        var inode: UInt64
        var changedAt: Double
    }

    /// The file's identity; throws when it can't be read.
    static func identity(path: String) throws -> Identity {
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        return Identity(size: (attrs[.size] as? NSNumber)?.uint64Value ?? 0,
                        inode: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
                        changedAt: (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }

    /// The file's SHA-256, lowercase hex, read a few MiB at a time (a disk
    /// image is tens of gigabytes).
    static func sha256(path: String) throws -> String {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

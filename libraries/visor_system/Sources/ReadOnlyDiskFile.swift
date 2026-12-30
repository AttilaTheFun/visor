// The one reader of a read-only disk's file on this Mac, used by both the
// server (the add and Check Again routes) and the container engine (telling a
// changed file at a start), so the two never disagree on a file's identity or
// its hash. It opens the file once, checks the opened descriptor is a regular
// file (not a symlink to one, whose target could change unseen), reads its
// identity from that descriptor (size, inode and ctime in nanoseconds), and
// hashes it SHA-256 a few MiB at a time — freeing each chunk, so a 75 GB file
// doesn't stay in memory, and stopping at once when cancelled. After the hash
// it checks the path still points at the same file. Nothing here writes.

import Crypto
import Foundation
import VisorProtocol

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum ReadOnlyDiskFile {
    /// A file's size, inode and ctime in nanoseconds, from one `stat`.
    public struct Identity: Equatable, Sendable {
        public var size: UInt64
        public var inode: UInt64
        public var ctimeNanos: Int64

        public init(size: UInt64, inode: UInt64, ctimeNanos: Int64) {
            self.size = size
            self.inode = inode
            self.ctimeNanos = ctimeNanos
        }
    }

    public struct Failure: Error, CustomStringConvertible, Sendable {
        public var description: String
        init(_ description: String) { self.description = description }
    }

    /// The identity of a regular file at `path`; throws when it's missing, a
    /// symlink, or not a regular file. Opens with O_NOFOLLOW so a symlink in
    /// the file's own place is refused, and reads the opened descriptor.
    public static func identity(path: String) throws -> Identity {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure("the file can't be opened: \(path)") }
        defer { close(fd) }
        return try identity(fd: fd, path: path)
    }

    private static func identity(fd: Int32, path: String) throws -> Identity {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Failure("the file can't be read: \(path)") }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw Failure("that isn't a plain file: \(path)") }
        return Identity(size: UInt64(info.st_size), inode: UInt64(info.st_ino), ctimeNanos: Self.ctimeNanos(info))
    }

    private static func ctimeNanos(_ info: stat) -> Int64 {
        #if canImport(Darwin)
        let spec = info.st_ctimespec
        #else
        let spec = info.st_ctim
        #endif
        return Int64(spec.tv_sec) * 1_000_000_000 + Int64(spec.tv_nsec)
    }

    /// The file's SHA-256 (lowercase hex) and the identity of the descriptor
    /// it was read from, having checked the path still names that same file
    /// after. `progress` is called with the bytes read so far; `isCancelled`
    /// stops it (throwing). Throws when the file is a symlink or not a plain
    /// file, or when it changed while it was read.
    public static func read(path: String, progress: (UInt64) -> Void = { _ in },
                            isCancelled: () -> Bool = { false }) throws -> (sha256: String, identity: Identity) {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure("the file can't be opened: \(path)") }
        defer { close(fd) }
        let recorded = try identity(fd: fd, path: path)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var hasher = SHA256()
        var read: UInt64 = 0
        while true {
            if isCancelled() { throw CancellationError() }
            let chunk = try pooled { try handle.read(upToCount: 4 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            pooled { hasher.update(data: chunk) }
            read += UInt64(chunk.count)
            progress(read)
        }
        // The path still names the file we hashed (not another swapped in).
        let after = try identity(path: path)
        guard after == recorded else { throw Failure("the file changed while it was read: \(path)") }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (digest, recorded)
    }

    /// `body`, run inside an autorelease pool on Apple's platforms (so each
    /// chunk's bytes are freed as it loops, not held to the end), and plainly
    /// elsewhere (there's no such pool on Linux, where this never runs on a
    /// real disk anyway).
    #if canImport(Darwin)
    private static func pooled<T>(_ body: () throws -> T) rethrows -> T { try autoreleasepool(invoking: body) }
    #else
    private static func pooled<T>(_ body: () throws -> T) rethrows -> T { try body() }
    #endif

    /// Why a disk's file differs from when it was added (gone, a symlink, not
    /// a plain file, or its size, inode or ctime changed); nil when it's as it
    /// was. Reads only the identity, never the whole file; compared exactly.
    public static func changed(_ disk: ContainerReadOnlyDisk) -> String? {
        guard let now = try? identity(path: disk.path) else {
            return "its file isn't a plain file on this Mac any more"
        }
        if now.size != disk.size || now.inode != disk.inode || now.ctimeNanos != disk.ctimeNanos {
            return "its file changed since it was added"
        }
        return nil
    }

    /// Whether `path`, with its symlinks resolved, is under (or is) one of
    /// `folders`, each also resolved: a file an agent in the container could
    /// write, through a shared folder.
    public static func isUnderSharedFolder(_ path: String, folders: [String]) -> Bool {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        for folder in folders {
            let base = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
            if resolved == base || resolved.hasPrefix(base + "/") { return true }
        }
        return false
    }
}

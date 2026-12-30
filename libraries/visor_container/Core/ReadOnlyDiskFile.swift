// The one reader of a read-only disk's file on this Mac, used by both the
// container engine (telling a changed file at a start) and the server (the add
// and Check Again routes, which reach it through the ReadOnlyDiskReading the
// Mac's binary gives them), so the two never disagree on a file's identity or
// its hash. It opens the file once with O_NOFOLLOW (a symlink in the file's
// place is refused), checks the opened descriptor is a regular file (not a
// symlink to one, whose target could change unseen), reads its identity from
// that descriptor (size, inode and ctime in nanoseconds), and hashes it
// SHA-256 a few MiB at a time — freeing each chunk (an autorelease pool on
// Apple's platforms), so a 75 GB file doesn't stay in memory, and stopping at
// once when cancelled. After the hash it checks the path still points at the
// same file. Nothing here writes. It lives here, not in visor_system, because
// it needs this Mac's `stat` fields and pool, which differ by platform.

import Crypto
import Foundation
import VisorProtocol

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct ReadOnlyDiskFile: ReadOnlyDiskReading {
    public init() {}

    public struct Failure: Error, CustomStringConvertible, Sendable {
        public var description: String
        init(_ description: String) { self.description = description }
    }

    /// The identity of a regular file at `path`; throws when it's missing, a
    /// symlink, or not a regular file. Opens with O_NOFOLLOW so a symlink in
    /// the file's own place is refused, O_NONBLOCK so a named pipe (or other
    /// special file) with no writer can't make the open wait for ever (it has
    /// no effect on a plain file, which is all that's taken), and O_CLOEXEC;
    /// then reads the opened descriptor.
    public func identity(path: String) throws -> ContainerReadOnlyDiskIdentity {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("the file can't be opened: \(path)") }
        defer { close(fd) }
        return try Self.identity(fd: fd, path: path)
    }

    private static func identity(fd: Int32, path: String) throws -> ContainerReadOnlyDiskIdentity {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Failure("the file can't be read: \(path)") }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw Failure("that isn't a plain file: \(path)") }
        return ContainerReadOnlyDiskIdentity(size: UInt64(info.st_size), inode: UInt64(info.st_ino), ctimeNanos: ctimeNanos(info))
    }

    private static func ctimeNanos(_ info: stat) -> Int64 {
        #if canImport(Darwin)
        let spec = info.st_ctimespec
        #else
        let spec = info.st_ctim
        #endif
        return Int64(spec.tv_sec) * 1_000_000_000 + Int64(spec.tv_nsec)
    }

    public func read(path: String, progress: @Sendable (UInt64) -> Void = { _ in },
                     isCancelled: @Sendable () -> Bool = { false }) throws -> (sha256: String, identity: ContainerReadOnlyDiskIdentity) {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("the file can't be opened: \(path)") }
        defer { close(fd) }
        let recorded = try Self.identity(fd: fd, path: path)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var hasher = SHA256()
        var read: UInt64 = 0
        while true {
            if isCancelled() { throw CancellationError() }
            let chunk = try Self.pooled { try handle.read(upToCount: 4 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            Self.pooled { hasher.update(data: chunk) }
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
    public func changed(_ disk: ContainerReadOnlyDisk) -> String? {
        guard let now = try? identity(path: disk.path) else {
            return "its file isn't a plain file on this Mac any more"
        }
        if now.size != disk.size || now.inode != disk.inode || now.ctimeNanos != disk.ctimeNanos {
            return "its file changed since it was added"
        }
        return nil
    }
}

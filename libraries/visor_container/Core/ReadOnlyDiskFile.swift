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
// same file. It also reads the ext4 superblock cheaply (`ext4Problem`) so an
// image that isn't ext4, wasn't closed cleanly, or is cut short is refused at
// adding and at each start, never failing a boot. Nothing here writes. It
// lives here, not in visor_system, because it needs this Mac's `stat` fields
// and pool, which differ by platform.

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

    /// Why the file isn't an ext4 image this Mac can safely attach read-only —
    /// it has no ext4 superblock (not an ext4 image), it was not unmounted
    /// cleanly (its journal would need replaying, which a read-only device
    /// can't do, so Linux would refuse the mount), or it says it holds more
    /// blocks than the file has (cut short) — or nil when the superblock is
    /// sound. A few bytes read from the superblock (1024 bytes at offset 1024);
    /// cheap enough to run at adding and at every start, so a bad image is
    /// refused up front and never fails a boot. It does NOT prove the whole
    /// filesystem mounts: a damaged group descriptor or root inode passes this
    /// and still fails at the boot, which the start-again-without-them path
    /// catches.
    public func ext4Problem(path: String) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return "not an ext4 disk image" }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return "not an ext4 disk image" }
        let fileSize = UInt64(info.st_size)
        var sb = [UInt8](repeating: 0, count: 1024)
        let read = sb.withUnsafeMutableBytes { pread(fd, $0.baseAddress, 1024, 1024) }
        guard read == 1024 else { return "not an ext4 disk image" }
        func le16(_ offset: Int) -> UInt16 { UInt16(sb[offset]) | (UInt16(sb[offset + 1]) << 8) }
        func le32(_ offset: Int) -> UInt32 {
            UInt32(sb[offset]) | (UInt32(sb[offset + 1]) << 8) | (UInt32(sb[offset + 2]) << 16) | (UInt32(sb[offset + 3]) << 24)
        }
        // s_magic (offset 0x38) is 0xEF53 on every ext2/3/4 filesystem.
        guard le16(0x38) == 0xEF53 else { return "not an ext4 disk image" }
        // s_feature_incompat (offset 0x60): the needs-recovery bit (0x4) is set
        // when the journal was not replayed at the last unmount.
        let incompat = le32(0x60)
        if incompat & 0x0004 != 0 { return "the disk image wasn't closed cleanly; make it again or unmount it properly" }
        // Block count (s_blocks_count_lo at 0x4, high half at 0x150 when the
        // 64bit feature, 0x80, is set) times block size (1024 << s_log_block_size
        // at 0x18) must fit in the file.
        let logBlockSize = le32(0x18)
        guard logBlockSize <= 6 else { return "not an ext4 disk image" }  // ext4 blocks are 1 KiB … 64 KiB
        let blockSize = UInt64(1024) << logBlockSize
        var blocks = UInt64(le32(0x4))
        if incompat & 0x0080 != 0 { blocks |= UInt64(le32(0x150)) << 32 }
        let (bytes, overflow) = blocks.multipliedReportingOverflow(by: blockSize)
        if overflow || bytes > fileSize { return "the disk image is cut short" }
        return nil
    }
}

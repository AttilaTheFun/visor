// The ext4 images the trial makes on this Mac, with Apple Containerization's
// own ext4 writer (ContainerizationEXT4.EXT4.Formatter) — no mkfs, no VM. Each
// is unjournalled (journal: nil), so there's never a journal to replay on a
// read-only device; the journalled case comes in with --journaled, made on
// Linux. A file's mode is a raw st_mode (type bits | permissions), so the
// setuid bit (0o4000) is just part of it.

import ContainerizationArchive  // InputStream: ReadableStream
import ContainerizationEXT4
import Foundation
import SystemPackage            // FilePath, which EXT4.Formatter takes

enum DiskImages {
    static let regularFile: UInt16 = 0o100000             // S_IFREG
    static let setuidProgram: UInt16 = 0o100000 | 0o4000 | 0o0755  // S_IFREG, setuid, rwxr-xr-x

    /// A file to put in an image: its absolute path in the filesystem, bytes,
    /// mode and owner.
    struct Entry {
        let path: String
        let content: Data
        let mode: UInt16
        let uid: UInt32
        let gid: UInt32

        init(_ path: String, _ content: Data, mode: UInt16 = regularFile, uid: UInt32 = 0, gid: UInt32 = 0) {
            self.path = path
            self.content = content
            self.mode = mode
            self.uid = uid
            self.gid = gid
        }
    }

    /// Writes a sound, unjournalled ext4 image of `sizeBytes` at `url` holding
    /// `entries`, then reads each back out of it: a file that didn't arrive
    /// whole is this tool's fault, and says so here rather than in the guest.
    static func format(at url: URL, sizeBytes: UInt64, _ entries: [Entry]) throws {
        try? FileManager.default.removeItem(at: url)
        let formatter = try EXT4.Formatter(FilePath(url.path), minDiskSize: sizeBytes, journal: nil)
        for entry in entries {
            // The formatter reads the stream but doesn't open it: unopened, it
            // gives nothing, and the file is written empty without an error.
            let stream = InputStream(data: entry.content)
            stream.open()
            defer { stream.close() }
            try formatter.create(path: FilePath(entry.path), mode: entry.mode, buf: stream, uid: entry.uid, gid: entry.gid)
        }
        try formatter.close()
        let reader = try EXT4.EXT4Reader(blockDevice: FilePath(url.path))
        for entry in entries {
            let written = try reader.readFile(at: FilePath(entry.path))
            guard written == entry.content else {
                throw TrialError("\(entry.path) in \(url.lastPathComponent) has \(written.count) bytes that aren't the \(entry.content.count) it was given")
            }
        }
    }

    /// A sound image, then its group-descriptor table (the block after the
    /// superblock) overwritten: the superblock still reads as a sound ext4
    /// (the cheap check passes), but Linux can't mount it. The case that
    /// reaches the boot and the start-again-without-the-disks path.
    static func damagedGroupDescriptors(at url: URL, sizeBytes: UInt64) throws {
        try format(at: url, sizeBytes: sizeBytes, [Entry("/payload", Data("damaged".utf8))])
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        // 4 KiB blocks: the superblock is at offset 1024 (in block 0); the
        // group descriptors start at block 1. Garble block 1, not the
        // superblock, so the magic, the clean-unmount bit and the size still
        // read as sound.
        try handle.seek(toOffset: 4096)
        try handle.write(contentsOf: Data(repeating: 0xA5, count: 4096))
    }

    /// A sound image truncated to half its length: the superblock says it
    /// holds more blocks than the file now has (cut short).
    static func cutShort(at url: URL, sizeBytes: UInt64) throws {
        try format(at: url, sizeBytes: sizeBytes, [Entry("/payload", Data("cut".utf8))])
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: sizeBytes / 2)
    }

    /// Bytes that aren't an ext4 filesystem at all.
    static func notExt4(at url: URL, sizeBytes: UInt64) throws {
        try? FileManager.default.removeItem(at: url)
        try Data(count: Int(sizeBytes)).write(to: url)
    }

    /// `count` incompressible bytes (a cheap xorshift fill — not for secrets,
    /// just a large file whose SHA-256 is meaningful).
    static func largeBytes(_ count: Int) -> Data {
        var data = Data(count: count)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        data.withUnsafeMutableBytes { raw in
            let words = raw.bindMemory(to: UInt64.self)
            for i in 0..<words.count {
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                words[i] = state
            }
        }
        return data
    }
}

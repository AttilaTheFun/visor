// What a container's disk says of itself, read from its file without
// mounting it: ext4's superblock (docs.kernel.org, "The Super Block").

import Foundation

public struct DiskHeader: Equatable, Sendable {
    /// Unmounted, with nothing left to replay or check.
    public var clean: Bool
    public var hasJournal: Bool
    /// The errors its kernel has counted, over all its mounts.
    public var errors: Int
    /// When the first was.
    public var firstError: Date?
    /// When the last was.
    public var lastError: Date?
    /// When its superblock was last written, in seconds since 1970: the same
    /// at two looks where it wasn't mounted between them.
    public var written: UInt32

    /// Nil when `file` can't be read, or holds no ext4.
    public static func read(_ file: URL) -> DiskHeader? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: 1024)) != nil, let bytes = try? handle.read(upToCount: 1024) else { return nil }
        return DiskHeader(superblock: Data(bytes))
    }

    init?(superblock: Data) {
        let bytes = [UInt8](superblock)
        guard bytes.count == 1024 else { return nil }
        func number(_ at: Int, _ size: Int) -> UInt32 { (0..<size).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * UInt32($1)) } }
        guard number(0x38, 2) == 0xEF53 else { return nil }
        let state = number(0x3A, 2)
        hasJournal = number(0x5C, 4) & 0x4 != 0
        // Without a journal the kernel takes "valid" away while it's mounted;
        // with one it marks it as having something to replay instead.
        clean = state & 0x1 != 0 && number(0x60, 4) & 0x4 == 0
        errors = Int(number(0x194, 4))
        func time(_ at: Int) -> Date? {
            let seconds = number(at, 4)
            return seconds == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(seconds))
        }
        firstError = time(0x198)
        lastError = time(0x1CC)
        written = number(0x30, 4)
    }

    /// As the log has it.
    var said: String {
        (clean ? "clean" : "not unmounted cleanly") + (hasJournal ? ", with a journal" : ", without a journal")
            + (errors == 0 ? "" : ", \(errors) error\(errors == 1 ? "" : "s") counted")
    }
}

import Foundation

/// A read-only disk a person added to the Sessions container (Settings): a
/// disk image file on this Mac, attached read-only at a whole path in the
/// container, with the SHA-256 the person had from whoever made it. What's
/// kept of it: its place, and the file's identity as it was when the checksum
/// was checked (size, inode and ctime in nanoseconds), so a changed file can
/// be told at a start without reading the whole thing again. Visor never
/// writes, copies or deletes the file.
public struct ContainerReadOnlyDisk: Codable, Equatable, Sendable {
    /// The disk image file on this Mac (an absolute path).
    public var path: String
    /// Where it's mounted in the container (an absolute, whole path).
    public var place: String
    /// Its SHA-256, lowercase hex, as checked when it was added.
    public var sha256: String
    /// The file's size in bytes at the check.
    public var size: UInt64
    /// The file's inode at the check (a replaced file has another).
    public var inode: UInt64
    /// The file's ctime at the check, in nanoseconds since 1970 (the inode's
    /// last change: it moves when the file is written or replaced, and can't
    /// be set back the way the modification time can). Compared exactly.
    public var ctimeNanos: Int64

    public init(path: String, place: String, sha256: String, size: UInt64, inode: UInt64, ctimeNanos: Int64) {
        self.path = path
        self.place = place
        self.sha256 = sha256
        self.size = size
        self.inode = inode
        self.ctimeNanos = ctimeNanos
    }

    /// At most this many read-only disks on one container.
    public static let maximum = 4

    /// The places a disk may not be mounted at: the VM's and the container's
    /// own, and the shared folders (everything under /Volumes and
    /// /opt/visor). A disk's place may be neither one of these nor inside or
    /// over one.
    static let forbiddenRoots = [
        "/usr", "/etc", "/proc", "/sys", "/dev", "/run", "/tmp", "/root", "/var",
        "/bin", "/sbin", "/lib", "/lib64", "/boot", "/home", "/mnt", "/srv", "/media",
        "/opt/visor", "/Volumes",
    ]

    /// Whether `place` is a whole, absolute path: no empty, `.` or `..` step,
    /// and no trailing slash.
    static func isWholePath(_ place: String) -> Bool {
        guard place.hasPrefix("/"), place.count > 1, !place.hasSuffix("/") else { return false }
        let steps = place.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        return steps.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// Whether `a` is the same path as `b`, or inside it, or over it.
    public static func isInOrOver(_ a: String, _ b: String) -> Bool {
        a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
    }

    /// Why a disk can't be mounted at `place`; nil when it can.
    public static func refusal(place: String) -> String? {
        let place = place.trimmingCharacters(in: .whitespaces)
        guard isWholePath(place) else {
            return "A read-only disk's place is a whole path in the container, such as /opt/data."
        }
        if forbiddenRoots.contains(where: { isInOrOver(place, $0) }) {
            return "A read-only disk can't be mounted at \(place): that's the container's own or a shared folder."
        }
        return nil
    }

    /// The disk with nothing around its words.
    public var trimmed: ContainerReadOnlyDisk {
        var copy = self
        copy.path = path.trimmingCharacters(in: .whitespaces)
        copy.place = place.trimmingCharacters(in: .whitespaces)
        copy.sha256 = sha256.trimmingCharacters(in: .whitespaces).lowercased()
        return copy
    }

    /// Whether `text` is a SHA-256: 64 lowercase hex digits.
    public static func isSHA256(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// Whether `path`, with its symlinks resolved, is under (or is) one of
    /// `folders`, each also resolved: a file an agent in the container could
    /// write, through a shared folder, so not to be trusted read-only.
    public static func isUnderSharedFolder(_ path: String, folders: [String]) -> Bool {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        for folder in folders {
            let base = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
            if resolved == base || resolved.hasPrefix(base + "/") { return true }
        }
        return false
    }

    /// `value` as a UInt64, or 0 when it isn't a whole number in range.
    /// `UInt64(exactly:)` is nil for a negative, fractional, infinite or
    /// out-of-range value (2^64 included, where a `<= Double(UInt64.max)`
    /// guard would wrongly pass), so it never traps.
    static func whole(_ value: Double?) -> UInt64 {
        value.flatMap { UInt64(exactly: $0) } ?? 0
    }

    /// `value` as an Int64, or 0 when it isn't a whole number in range
    /// (2^63 and infinity included); never a trap.
    static func signed(_ value: Double?) -> Int64 {
        value.flatMap { Int64(exactly: $0) } ?? 0
    }

    /// For the wire (the controls a client is shown), not for keeping: the
    /// server persists a disk through Codable (its size, inode and ctime
    /// exact), and only shows it over this JSON. A ctime in nanoseconds is
    /// larger than a Double holds exactly (about 2^53), so it's rounded here
    /// by up to a few hundred nanoseconds — harmless, because no client sends
    /// it back to be kept or compared. The exact value lives in the settings.
    public var json: JSONValue {
        .object([
            "path": .string(path), "place": .string(place), "sha256": .string(sha256),
            "size": .number(Double(size)), "inode": .number(Double(inode)), "ctimeNanos": .number(Double(ctimeNanos)),
        ])
    }

    public init?(json: JSONValue) {
        guard let fields = json.object,
              let path = fields["path"]?.string,
              let place = fields["place"]?.string,
              let sha256 = fields["sha256"]?.string
        else { return nil }
        self.init(path: path, place: place, sha256: sha256,
                  size: Self.whole(fields["size"]?.double),
                  inode: Self.whole(fields["inode"]?.double),
                  ctimeNanos: Self.signed(fields["ctimeNanos"]?.double))
    }
}

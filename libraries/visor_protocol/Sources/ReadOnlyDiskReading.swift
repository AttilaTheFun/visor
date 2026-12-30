/// Reading a read-only disk's file on this Mac: its identity (cheap, a stat)
/// and its whole SHA-256 (slow, read a few MiB at a time). The one reader
/// lives in the container engine's module (it needs this Mac's `stat` fields
/// and an autorelease pool, which differ by platform); the server reaches it
/// through this protocol, given it by the binary that runs on a Mac, so the
/// server and the engine never disagree on a file's identity or its hash.
/// Nothing here writes. Nil where there's no engine (Linux, a test without
/// one): the read-only disk routes then say so.
public protocol ReadOnlyDiskReading: Sendable {
    /// The identity of a regular file at `path`; throws when it's missing, a
    /// symlink, or not a plain file.
    func identity(path: String) throws -> ContainerReadOnlyDiskIdentity

    /// The file's SHA-256 (lowercase hex) and the identity it was read from,
    /// having checked the path still names that same file after. `progress` is
    /// called with the bytes read so far; `isCancelled` stops it (throwing).
    /// Throws when the file is a symlink or not a plain file, or changed while
    /// it was read.
    func read(path: String, progress: @Sendable (UInt64) -> Void,
              isCancelled: @Sendable () -> Bool) throws -> (sha256: String, identity: ContainerReadOnlyDiskIdentity)

    /// Why the file isn't an ext4 image to attach read-only — not an ext4
    /// image, not closed cleanly (its journal can't be replayed on a read-only
    /// device), or cut short — or nil. A few bytes of the superblock, run at
    /// adding and at each start so a bad image is refused up front; it does not
    /// prove the whole filesystem mountable.
    func ext4Problem(path: String) -> String?
}

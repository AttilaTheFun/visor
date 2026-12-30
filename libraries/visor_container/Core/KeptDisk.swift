// A disk set aside when its container was given another image, in
// `<container>/kept/`: whole, with its record beside it. It comes back when
// the container starts on that image, at that size, again; until then it's
// kept until a person deletes it (Settings). Nothing else deletes one.

import Foundation

public struct KeptDisk: Identifiable, Equatable, Sendable {
    public var file: URL
    /// The image's digest.
    public var image: ImageDigest
    public var gib: Int
    /// A disk set aside to recover from (damaged, or replaced by a New
    /// Disk): it never comes back by itself, only recovered from and
    /// deleted by hand. The others come back on their image and size.
    public var recovery: Bool = false

    public var id: String { file.path }

    /// What it takes of this Mac's disk, at most (blocks it still shares
    /// with its template are counted too); nil when it can't be told.
    public var allocatedBytes: Int? {
        var said = stat()
        return stat(file.path, &said) == 0 ? Int(said.st_blocks) * 512 : nil
    }

    /// Deleted, its record with it: a person's click alone.
    public func delete() throws {
        try FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: ContainerLayout.record(ofKept: file))
    }
}

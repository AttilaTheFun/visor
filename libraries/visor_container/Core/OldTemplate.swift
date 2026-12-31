// An image's unpacked copy (`templates/`) that no container starts from any
// more: one of an earlier release's image, another image or another disk
// size. A container's own disk is a clone of it, whole without it. One that a
// disk set aside was made from isn't old: starting on that disk again takes
// it. One without a journal (from before 0.114, in `templates/` itself) is
// never cloned again, whatever its image. Deleted by a person's click
// (Settings), or a day after an update (OldTemplateSweep).

import Foundation

public struct OldTemplate: Equatable, Sendable {
    public var file: URL

    /// What it takes of this Mac's disk, at most: blocks a container's disk
    /// still shares with it stay.
    public var allocatedBytes: Int {
        var said = stat()
        return stat(file.path, &said) == 0 ? Int(said.st_blocks) * 512 : 0
    }

    /// One with a journal, which a container may be made from again.
    func isJournaled(in layout: ContainerLayout) -> Bool { file.deletingLastPathComponent().lastPathComponent == layout.journaledTemplates.lastPathComponent }

    /// Deleted, once no container is being given its files.
    public static func delete(_ old: [OldTemplate], in layout: ContainerLayout) async throws {
        try await AssetTurns.shared.run(layout.root.path) {
            for one in old where FileManager.default.fileExists(atPath: one.file.path) { try FileManager.default.removeItem(at: one.file) }
        }
    }
}

extension ContainerLayout {
    /// The templates but those of `used` (each container's image and size as
    /// set, what it starts from next) and of either's disks set aside; all
    /// those without a journal.
    public func oldTemplates(besides used: [(image: ImageDigest, gib: Int)]) -> [OldTemplate] {
        let aside = [Self.sessions, Self.admin].flatMap { ContainerLayout(root: root, container: $0).keptDisks() }.map { ($0.image, $0.gib) }
        let kept = Set((used.map { ($0.image, $0.gib) } + aside).map { template(image: $0.0, gib: UInt64($0.1)).lastPathComponent })
        return copies(in: templates) + copies(in: journaledTemplates).filter { !kept.contains($0.file.lastPathComponent) }
    }

    /// Whether what each of this container's disks was made from can be told:
    /// the one in place by its record, those set aside by their names.
    var disksAreKnown: Bool {
        let files = FileManager.default
        if files.fileExists(atPath: rootfs.path), RootfsRecord.read(rootfsRecord).flatMap({ ImageDigest($0.image) }) == nil { return false }
        guard files.fileExists(atPath: keptFolder.path) else { return true }
        guard let names = try? files.contentsOfDirectory(atPath: keptFolder.path) else { return false }
        return names.count { $0.hasSuffix(".ext4") } == keptDisks().count
    }

    private func copies(in folder: URL) -> [OldTemplate] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // A hidden one is being unpacked.
        return names.sorted().filter { $0.hasSuffix(".ext4") && !$0.hasPrefix(".") }.map { OldTemplate(file: folder.appendingPathComponent($0)) }
    }
}

// The parts of Visor's volume, measured: the containers' disks, the disks
// set aside, the copies of images no container starts from, the rest of the
// containers' folder, and everything else at the volume's top, whoever put it
// there, by its own name. Read alone: nothing is changed.

import Foundation

public struct VolumeParts: Sendable {
    /// The containers' folder on it, at the volume's top.
    public var layout: ContainerLayout
    /// Each container's image and size as set; nil while one can't be told,
    /// and then no copy of an image is said to be unused.
    public var used: @Sendable () -> [(image: ImageDigest, gib: Int)]?

    public init(layout: ContainerLayout, used: @escaping @Sendable () -> [(image: ImageDigest, gib: Int)]?) {
        self.layout = layout
        self.used = used
    }

    /// Takes minutes where a folder has many files.
    public func measured() -> [VolumeRoom.Part] {
        let volume = layout.root.deletingLastPathComponent()
        let sessions = ContainerLayout(root: layout.root), admin = ContainerLayout(root: layout.root, container: ContainerLayout.admin)
        let aside = (sessions.keptDisks() + admin.keptDisks()).reduce(0) { $0 + ($1.allocatedBytes ?? 0) }
        let copies = used().map { layout.oldTemplates(besides: $0).reduce(0) { $0 + $1.allocatedBytes } } ?? 0
        let known = [VolumeRoom.Part(name: "the Sessions container's disk", bytes: FolderSize.allocated(sessions.rootfs, on: volume)),
                     VolumeRoom.Part(name: "the Admin container's disk", bytes: FolderSize.allocated(admin.rootfs, on: volume)),
                     VolumeRoom.Part(name: "copies of earlier images", bytes: copies, removal: .fetchedAgain),
                     VolumeRoom.Part(name: "disks set aside", bytes: aside, removal: .mayBeOnlyCopy)]
        let rest = FolderSize.allocated(layout.root, on: volume) - known.reduce(0) { $0 + $1.bytes }
        // The system's own there are hidden (.Spotlight-V100, .fseventsd).
        let others = ((try? FileManager.default.contentsOfDirectory(atPath: volume.path)) ?? [])
            .filter { !$0.hasPrefix(".") && $0 != layout.root.lastPathComponent }
        return known + [VolumeRoom.Part(name: "the rest of \(layout.root.lastPathComponent)", bytes: max(0, rest))]
            + others.map { VolumeRoom.Part(name: $0, bytes: FolderSize.allocated(volume.appendingPathComponent($0), on: volume)) }
    }
}

// The parts of Visor's volume, measured: the containers' disks, the disks
// set aside, the copies of images no container starts from, and the folders
// of what the agents and others keep there. Read alone: nothing is changed.

import Foundation

public struct VolumeParts: Sendable {
    /// The containers' folder on it.
    public var layout: ContainerLayout
    /// Other folders on it, by the name a person knows each by.
    public var folders: [(name: String, url: URL)]
    /// Each container's image and size as set; nil while one can't be told,
    /// and then no copy of an image is said to be unused.
    public var used: @Sendable () -> [(image: ImageDigest, gib: Int)]?

    public init(layout: ContainerLayout, folders: [(name: String, url: URL)], used: @escaping @Sendable () -> [(image: ImageDigest, gib: Int)]?) {
        self.layout = layout
        self.folders = folders
        self.used = used
    }

    /// Takes minutes where a folder has many files.
    public func measured() -> [VolumeRoom.Part] {
        let volume = layout.root.deletingLastPathComponent()
        let sessions = ContainerLayout(root: layout.root), admin = ContainerLayout(root: layout.root, container: ContainerLayout.admin)
        let aside = (sessions.keptDisks() + admin.keptDisks()).reduce(0) { $0 + ($1.allocatedBytes ?? 0) }
        let copies = used().map { layout.oldTemplates(besides: $0).reduce(0) { $0 + $1.allocatedBytes } } ?? 0
        return [VolumeRoom.Part(name: "the Sessions container's disk", bytes: FolderSize.allocated(sessions.rootfs, on: volume)),
                VolumeRoom.Part(name: "the Admin container's disk", bytes: FolderSize.allocated(admin.rootfs, on: volume)),
                VolumeRoom.Part(name: "disks set aside", bytes: aside, deletable: true),
                VolumeRoom.Part(name: "copies of earlier images", bytes: copies, deletable: true)]
            + folders.map { VolumeRoom.Part(name: $0.name, bytes: FolderSize.allocated($0.url, on: volume)) }
    }
}

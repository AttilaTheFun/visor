// The read-only disks a person added, at a boot: each verified cheaply (its
// file still a plain file, same size, inode and ctime as when it was added;
// its ext4 superblock sound — an ext4 image, closed cleanly, not cut short),
// its file not somewhere the container could write to it (under a shared
// folder), attached read-only, and reported in the status. A disk that
// doesn't pass is left off, with a reason, and Settings offers "Check Again".
// A bad image is caught here and at adding, so it never reaches a boot; only a
// disk that passes every check yet still fails to mount makes the boot fail,
// and then the engine starts once more without the read-only disks.

import Foundation
import VisorProtocol

extension ContainerEngine {
    /// The disks to attach at a boot, and the status of each. `without`
    /// leaves them all off (the retry after a boot that failed with them).
    func resolveReadOnlyDisks(_ configuration: ContainerEngineConfiguration, without: Bool = false)
        -> (attach: [ContainerBootSpec.Disk], status: [ContainerReadOnlyDiskStatus]) {
        // Folders a disk image could be rewritten from: the ones the container
        // is given read-write (Sessions, and the checkouts' folder), where an
        // agent could, and Visor's own containers folder, where it keeps and
        // rewrites the root disks and templates. Either would make its
        // read-only mount no longer what was added.
        let writable = sharedFolderPairs(configuration).map(\.host)
            + (((try? context.locate())?.root.path).map { [$0] } ?? [])
        let reader = ReadOnlyDiskFile()
        var attach: [ContainerBootSpec.Disk] = []
        var status: [ContainerReadOnlyDiskStatus] = []
        for disk in configuration.readOnlyDisks {
            if without {
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: false, off: "the container couldn't start with it"))
            } else if ContainerReadOnlyDisk.isUnderSharedFolder(disk.path, folders: writable) {
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: false,
                                                          off: "its file is in a folder the container can write to, or that Visor rewrites, so it can't be trusted read-only"))
            } else if let reason = reader.changed(disk) {
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: false, off: reason))
            } else if let reason = reader.ext4Problem(path: disk.path) {
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: false, off: reason))
            } else {
                attach.append(ContainerBootSpec.Disk(source: disk.path, destination: disk.place))
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: true))
            }
        }
        return (attach, status)
    }
}

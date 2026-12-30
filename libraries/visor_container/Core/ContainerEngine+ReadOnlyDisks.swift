// The read-only disks a person added, at a boot: each verified cheaply (its
// file still a plain file, same size, inode and ctime as when it was added),
// its file not somewhere the container could write to it (under a shared
// folder), attached read-only, and reported in the status. A disk that
// doesn't pass is left off, with a reason, and Settings offers "Check Again".
// If the boot fails with the disks, the engine starts once more without them.

import Foundation
import VisorProtocol

extension ContainerEngine {
    /// The disks to attach at a boot, and the status of each. `without`
    /// leaves them all off (the retry after a boot that failed with them).
    func resolveReadOnlyDisks(_ configuration: ContainerEngineConfiguration, without: Bool = false)
        -> (attach: [ContainerBootSpec.Disk], status: [ContainerReadOnlyDiskStatus]) {
        // The folders the container is given read-write (Sessions, and the
        // checkouts' folder): a disk image in one of them an agent could
        // rewrite, so its read-only mount would no longer be what was added.
        let writable = sharedFolderPairs(configuration).map(\.host)
        let reader = ReadOnlyDiskFile()
        var attach: [ContainerBootSpec.Disk] = []
        var status: [ContainerReadOnlyDiskStatus] = []
        for disk in configuration.readOnlyDisks {
            if without {
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: false, off: "the container couldn't start with it"))
            } else if ContainerReadOnlyDisk.isUnderSharedFolder(disk.path, folders: writable) {
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: false,
                                                          off: "its file is in a folder the container can write to, so it can't be trusted read-only"))
            } else if let reason = reader.changed(disk) {
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: false, off: reason))
            } else {
                attach.append(ContainerBootSpec.Disk(source: disk.path, destination: disk.place))
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: true))
            }
        }
        return (attach, status)
    }
}

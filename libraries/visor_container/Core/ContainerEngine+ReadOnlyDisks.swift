// The read-only disks a person added, at a boot: each verified cheaply (its
// file still there, same size, inode and change time as when it was added),
// attached read-only, and reported in the status. A disk whose file changed
// is left off, with a reason, and Settings offers "Check Again". If the boot
// fails with the disks, the engine starts once more without them.

import Foundation
import VisorProtocol

extension ContainerEngine {
    /// The disks to attach at a boot, and the status of each. `without`
    /// leaves them all off (the retry after a boot that failed with them).
    func resolveReadOnlyDisks(_ configuration: ContainerEngineConfiguration, without: Bool = false)
        -> (attach: [ContainerBootSpec.Disk], status: [ContainerReadOnlyDiskStatus]) {
        var attach: [ContainerBootSpec.Disk] = []
        var status: [ContainerReadOnlyDiskStatus] = []
        for disk in configuration.readOnlyDisks {
            if without {
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: false, off: "the container couldn't start with it"))
            } else if let reason = ReadOnlyDiskFile.changed(disk) {
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: false, off: reason))
            } else {
                attach.append(ContainerBootSpec.Disk(source: disk.path, destination: disk.place))
                status.append(ContainerReadOnlyDiskStatus(place: disk.place, attached: true))
            }
        }
        return (attach, status)
    }
}

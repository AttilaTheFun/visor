// The settings a container's VM gets (macOS alone: Containerization's own
// types): what its processes may do, and the devices covered.

import Containerization
import Foundation
import Testing
import VisorContainer
import VisorContainerCore

@Suite struct ConfigurationTests {
    /// The Sessions container's and the admin one's come from the same settings.
    @Test(arguments: [ContainerEngine.name, ContainerEngine.adminName])
    func itGetsOnlyTheDevicesItNeeds(name: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("configuration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("file")
        let spec = ContainerBootSpec(name: name, kernel: file, initfs: file, rootfs: file, image: "image", store: folder, cpus: 2, memoryBytes: 1 << 30,
                                     shares: [], sockets: [], arguments: ["/bin/true"], mainLog: folder.appendingPathComponent("main.log"),
                                     bootLog: folder.appendingPathComponent("boot.log"))
        #expect(ContainerizationMachines.disk(spec).options == ["nodev"])
        // An image that asks for more is given no more.
        var image = LinuxProcessConfiguration()
        image.capabilities.ambient = [.mknod]
        let (config, base) = try ContainerizationMachines.configuration(spec, image: image)
        for process in [config.process, base] {
            let rights = process.capabilities
            for set in [rights.bounding, rights.effective, rights.inheritable, rights.permitted, rights.ambient] { #expect(!set.contains(.mknod)) }
            #expect(rights.bounding.contains(.chown) && rights.effective.contains(.setuid))
            #expect(!rights.bounding.contains(.sysAdmin) && !rights.bounding.contains(.sysPtrace))
        }
        // The main process alone sets the network up.
        #expect(config.process.capabilities.effective.contains(.netAdmin) && !base.capabilities.bounding.contains(.netAdmin))
        let masked = Set(config.maskedPaths)
        #expect(masked.isSuperset(of: ContainerDevices.covered) && masked.isSuperset(of: LinuxContainer.defaultMaskedPaths()))
        #expect(!masked.contains("/dev/null") && !masked.contains("/dev/kmsg"))
    }
}

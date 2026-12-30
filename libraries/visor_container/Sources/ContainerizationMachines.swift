// The container engine's VM on a Mac (ContainerBackend), on Apple's
// Containerization (a port of Shireworks' ContainerHelper.boot): the
// kernel, the init filesystem read-only as the VM's `/`, the root
// filesystem as the container's, a VM of the CPUs and memory asked (its
// guest's overhead on top), no network interface, the folders shared in over
// virtiofs, the relay's socket carried in, and the main process (with
// Containerization's init, so signals are forwarded and zombies reaped) in
// the image's environment, as root (with CAP_NET_ADMIN, for the guest's
// network). Needs the virtualization entitlement and
// a Mac that can make VMs.

import Containerization
import ContainerizationOCI
import ContainerizationOS
import Foundation
import VisorContainerCore

public struct ContainerizationMachines: ContainerBackend {
    /// The same image store's reader that fetched the assets.
    private let images: ContainerizationBackend

    public init(images: ContainerizationBackend) {
        self.images = images
    }

    public func boot(_ spec: ContainerBootSpec) async throws -> any ContainerMachine {
        let vmm = KeptVirtualMachine(VZVirtualMachineManager(
            kernel: Kernel(path: spec.kernel, platform: .linuxArm),
            initialFilesystem: .block(format: "ext4", source: spec.initfs.path, destination: "/", options: ["ro"]),
            rosetta: spec.rosetta))
        let image = try await images.imageConfig(spec.image, store: spec.store).map { LinuxProcessConfiguration(from: $0) }
        let (config, base) = try Self.configuration(spec, image: image)
        let container = try LinuxContainer(spec.name, rootfs: Self.disk(spec), vmm: vmm,
                                           vm: VMResources(cpus: spec.cpus, memoryInBytes: spec.memoryBytes + VMResources.guestMemoryOverhead),
                                           configuration: config)
        do {
            try await container.create()
            try await container.start()
            guard let vm = vmm.vm else { throw ContainerEngineError.notRunning }
            return ContainerizationMachine(container: container, vm: vm, base: base)
        } catch {
            // Without a VM there's nothing that could have the disk.
            guard let vm = vmm.vm else { throw error }
            throw ContainerBootFailure(error, machine: ContainerizationMachine(container: container, vm: vm, base: base))
        }
    }

    /// The container's own disk, which holds no devices.
    public static func disk(_ spec: ContainerBootSpec) -> Containerization.Mount {
        .block(format: "ext4", source: spec.rootfs.path, destination: "/", options: ["nodev"])
    }

    /// The container's settings, and those each process exec'd in it later
    /// starts from; `image`: what its image says of a process.
    public static func configuration(_ spec: ContainerBootSpec, image: LinuxProcessConfiguration?) throws -> (LinuxContainer.Configuration, LinuxProcessConfiguration) {
        var config = LinuxContainer.Configuration()
        if let image { config.process = image }
        // relay-client sets the guest's network up (netlink, nftables): root.
        config.process.user = ContainerizationOCI.User()
        config.process.arguments = spec.arguments
        let main = try LogWriter(spec.mainLog)
        config.process.stdout = main
        config.process.stderr = main
        // Only the devices it needs (ContainerDevices).
        config.maskedPaths += ContainerDevices.covered
        config.process.capabilities.remove(.mknod)
        // Each process exec'd later (an agent, say) starts from these
        // settings, with the rest of Containerization's default capabilities.
        let base = config.process
        // relay-client brings the guest's loopback up and sets its nftables:
        // CAP_NET_ADMIN, which the default set leaves out ("loopback up:
        // Operation not permitted", the bare-metal e2e of #481). The main
        // process alone has it.
        config.process.capabilities.bounding.append(.netAdmin)
        config.process.capabilities.effective.append(.netAdmin)
        config.process.capabilities.permitted.append(.netAdmin)
        // No network: no interface, no address. Its one way out is the relay.
        config.interfaces = []
        config.sockets = spec.sockets.map {
            UnixSocketConfiguration(source: URL(fileURLWithPath: $0.host), destination: URL(fileURLWithPath: $0.guest), direction: .into)
        }
        // Files in memory: 64 MB is too few for a browser. They count as
        // the memory of the session that writes them.
        if let shared = config.mounts.firstIndex(where: { $0.destination == "/dev/shm" }) {
            config.mounts[shared].options = config.mounts[shared].options.filter { !$0.hasPrefix("size=") } + ["size=1g"]
        }
        for share in spec.shares {
            config.mounts.append(.share(source: share.source, destination: share.destination, options: share.readOnly ? ["ro"] : []))
        }
        // Read-only disk images, attached read-only (the block device itself),
        // mounted ext4 with ro, nosuid and nodev: nothing in the guest can
        // write to the file, and it carries no devices or setuid programs.
        for disk in spec.disks {
            config.mounts.append(.block(format: "ext4", source: disk.source, destination: disk.destination, options: ["ro", "nosuid", "nodev"]))
        }
        config.cpus = spec.cpus
        config.memoryInBytes = spec.memoryBytes
        config.hostname = spec.name
        config.useInit = true
        config.bootLog = .file(path: spec.bootLog, append: false)
        return (config, base)
    }
}

private extension Containerization.LinuxCapabilities {
    /// Out of every set, so nothing started later can have it either.
    mutating func remove(_ name: CapabilityName) {
        bounding.removeAll { $0 == name }
        effective.removeAll { $0 == name }
        inheritable.removeAll { $0 == name }
        permitted.removeAll { $0 == name }
        ambient.removeAll { $0 == name }
    }
}

// Read-only disks a person added: each verified cheaply at a start (file
// there, a plain file, same size, inode and ctime), its file not somewhere
// the container could write to, attached read-only. A changed file is left
// off with a reason, not the whole container; a boot that fails with the
// disks starts again without them — but only once the failed VM has let go of
// the disk, never two VMs on one.

import Foundation
import Testing
@testable import VisorContainerCore
import VisorProtocol

extension EngineTests {
    /// A disk file in the rig, with the identity a kept disk would carry.
    /// Kept outside the container's own folders (Visor's Containers/) and the
    /// shared ones, so it isn't left off as a file the container could rewrite.
    private func aDisk(_ rig: Rig, at place: String, content: Data = ExtFourImage.sound()) throws -> ContainerReadOnlyDisk {
        let folder = rig.root.appendingPathComponent("external-disks", isDirectory: true)
        let file = folder.appendingPathComponent("ro-\(UUID().uuidString.prefix(8)).ext4")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try content.write(to: file)
        let id = try ReadOnlyDiskFile().identity(path: file.path)
        return ContainerReadOnlyDisk(path: file.path, place: place, sha256: String(repeating: "a", count: 64),
                                     size: id.size, inode: id.inode, ctimeNanos: id.ctimeNanos)
    }

    @Test func aReadOnlyDiskIsAttachedAndSaidThere() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        let disk = try aDisk(rig, at: "/opt/data")
        rig.change { $0.readOnlyDisks = [disk] }

        #expect(await engine.start().state == .running)
        let spec = try #require(await rig.machines.last).spec
        #expect(spec.disks == [ContainerBootSpec.Disk(source: disk.path, destination: "/opt/data")])
        #expect(await engine.status().readOnlyDisks == [ContainerReadOnlyDiskStatus(place: "/opt/data", attached: true)])
        _ = await engine.stop()
    }

    @Test func aChangedReadOnlyDiskIsLeftOffNotTheContainer() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        var disk = try aDisk(rig, at: "/opt/data")
        disk.size += 1  // the file isn't that size, so it's taken as changed
        rig.change { $0.readOnlyDisks = [disk] }

        #expect(await engine.start().state == .running, "the container still starts")
        #expect(try #require(await rig.machines.last).spec.disks.isEmpty, "the changed disk isn't attached")
        let status = await engine.status().readOnlyDisks
        #expect(status.count == 1 && status[0].place == "/opt/data" && !status[0].attached && status[0].off != nil)
        _ = await engine.stop()
    }

    @Test func aReadOnlyDiskWhoseFileIsGoneIsLeftOff() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        let disk = ContainerReadOnlyDisk(path: "/no/such/file.ext4", place: "/opt/data", sha256: String(repeating: "a", count: 64),
                                         size: 4096, inode: 1, ctimeNanos: 1)
        rig.change { $0.readOnlyDisks = [disk] }

        #expect(await engine.start().state == .running)
        #expect(try #require(await rig.machines.last).spec.disks.isEmpty)
        let status = await engine.status().readOnlyDisks
        #expect(status == [ContainerReadOnlyDiskStatus(place: "/opt/data", attached: false,
                                                       off: "its file isn't a plain file on this Mac any more")])
        _ = await engine.stop()
    }

    @Test func aFileUnderASharedFolderIsLeftOff() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()   // Sessions is shared read-write at /Volumes/Sessions
        let disk = ContainerReadOnlyDisk(path: "/Volumes/Sessions/x/a.ext4", place: "/opt/data",
                                         sha256: String(repeating: "a", count: 64), size: 4096, inode: 1, ctimeNanos: 1)
        rig.change { $0.readOnlyDisks = [disk] }

        #expect(await engine.start().state == .running)
        #expect(try #require(await rig.machines.last).spec.disks.isEmpty, "a file the container can write isn't attached")
        let status = await engine.status().readOnlyDisks
        #expect(status.count == 1 && !status[0].attached && (status[0].off?.contains("can write") ?? false))
        _ = await engine.stop()
    }

    @Test func aBootThatFailsWithTheDisksStartsAgainWithoutThem() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        let disk = try aDisk(rig, at: "/opt/data")
        rig.change { $0.readOnlyDisks = [disk] }
        await rig.machines.setFailsWithDisks(true)

        #expect(await engine.start().state == .running, "it starts without the disks after the first boot fails")
        #expect(try #require(await rig.machines.last).spec.disks.isEmpty, "the running VM has no read-only disk")
        let status = await engine.status().readOnlyDisks
        #expect(status.count == 1 && status[0].place == "/opt/data" && !status[0].attached)
        #expect(status[0].off == "the container couldn't start with it")
        _ = await engine.stop()
    }

    @Test func aFileInVisorsContainersFolderIsLeftOff() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        // Pointed at the container's own root filesystem, which Visor rewrites.
        let disk = ContainerReadOnlyDisk(path: rig.layout.root.appendingPathComponent("rootfs.ext4").path, place: "/opt/data",
                                         sha256: String(repeating: "a", count: 64), size: 4096, inode: 1, ctimeNanos: 1)
        rig.change { $0.readOnlyDisks = [disk] }

        #expect(await engine.start().state == .running)
        #expect(try #require(await rig.machines.last).spec.disks.isEmpty)
        let status = await engine.status().readOnlyDisks
        #expect(status.count == 1 && !status[0].attached && (status[0].off?.contains("Visor rewrites") ?? false))
        _ = await engine.stop()
    }

    @Test func aBootThatFailsWithTheDisksAndWhoseVMStaysDoesNotRetry() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        let disk = try aDisk(rig, at: "/opt/data")
        rig.change { $0.readOnlyDisks = [disk] }
        // The boot fails with the disks, and its VM stays (doesn't let go of
        // the disk): the engine must not start a second VM on the same disk.
        await rig.machines.setFailsWithDisks(true, vmStays: true)

        let status = await engine.start()
        #expect(status.state != .running, "it doesn't start a second VM on the held disk")
        #expect(await rig.machines.boots.count == 1, "no second boot")
        #expect(await rig.machines.bootsOnAMountedDisk == 0)
    }

    @Test func aFileThatIsntAnExt4ImageIsLeftOffNotTheContainer() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        let disk = try aDisk(rig, at: "/opt/data", content: Data(count: 4096))  // zeros: no ext4 magic
        rig.change { $0.readOnlyDisks = [disk] }

        #expect(await engine.start().state == .running, "the container still starts")
        #expect(try #require(await rig.machines.last).spec.disks.isEmpty, "a non-ext4 image isn't attached")
        let status = await engine.status().readOnlyDisks
        #expect(status == [ContainerReadOnlyDiskStatus(place: "/opt/data", attached: false, off: "not an ext4 disk image")])
        _ = await engine.stop()
    }

    @Test func aFileThatWasntClosedCleanlyIsLeftOff() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        // Sound but for the needs-recovery feature bit: it would need its
        // journal replayed, which a read-only device can't do.
        let disk = try aDisk(rig, at: "/opt/data", content: ExtFourImage.data(fileBytes: 4096, blocks: 4, incompat: 0x0004))
        rig.change { $0.readOnlyDisks = [disk] }

        #expect(await engine.start().state == .running)
        #expect(try #require(await rig.machines.last).spec.disks.isEmpty)
        let status = await engine.status().readOnlyDisks
        #expect(status.count == 1 && !status[0].attached
                && status[0].off == "the disk image wasn't closed cleanly; make it again or unmount it properly")
        _ = await engine.stop()
    }

    @Test func oneBadImageDoesNotCostASoundOne() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        let good = try aDisk(rig, at: "/opt/good")
        let bad = try aDisk(rig, at: "/opt/bad", content: ExtFourImage.data(fileBytes: 4096, blocks: 999))  // cut short
        rig.change { $0.readOnlyDisks = [good, bad] }

        #expect(await engine.start().state == .running)
        // No failed boot and retry: the bad one never reaches a mount, so the
        // sound one is attached on the first and only boot.
        #expect(await rig.machines.boots.count == 1)
        let spec = try #require(await rig.machines.last).spec
        #expect(spec.disks == [ContainerBootSpec.Disk(source: good.path, destination: "/opt/good")])
        let status = await engine.status().readOnlyDisks
        #expect(status.contains(ContainerReadOnlyDiskStatus(place: "/opt/good", attached: true)))
        #expect(status.contains(ContainerReadOnlyDiskStatus(place: "/opt/bad", attached: false, off: "the disk image is cut short")))
        _ = await engine.stop()
    }

    @Test func noReadOnlyDisksMeansNoneSaid() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        #expect(await engine.start().state == .running)
        #expect(try #require(await rig.machines.last).spec.disks.isEmpty)
        #expect(await engine.status().readOnlyDisks.isEmpty)
        _ = await engine.stop()
    }
}

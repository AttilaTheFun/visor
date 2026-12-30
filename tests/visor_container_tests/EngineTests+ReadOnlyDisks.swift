// Read-only disks a person added: each verified cheaply at a start (file
// there, same size, inode and change time), attached read-only. A changed
// file is left off with a reason, not the whole container; and a boot that
// fails with the disks starts again without them.

import Foundation
import Testing
@testable import VisorContainerCore
import VisorProtocol

extension EngineTests {
    /// A disk file in the rig, with the identity a kept disk would carry.
    private func aDisk(_ rig: Rig, at place: String, content: Data = Data(count: 4096)) throws -> ContainerReadOnlyDisk {
        let file = rig.layout.ownFolder.appendingPathComponent("ro-\(UUID().uuidString.prefix(8)).ext4")
        try FileManager.default.createDirectory(at: rig.layout.ownFolder, withIntermediateDirectories: true)
        try content.write(to: file)
        let id = try ReadOnlyDiskFile.identity(path: file.path)
        return ContainerReadOnlyDisk(path: file.path, place: place, sha256: String(repeating: "a", count: 64),
                                     size: id.size, inode: id.inode, changedAt: id.changedAt)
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
                                         size: 4096, inode: 1, changedAt: 1)
        rig.change { $0.readOnlyDisks = [disk] }

        #expect(await engine.start().state == .running)
        #expect(try #require(await rig.machines.last).spec.disks.isEmpty)
        let status = await engine.status().readOnlyDisks
        #expect(status == [ContainerReadOnlyDiskStatus(place: "/opt/data", attached: false, off: "its file isn't on this Mac any more")])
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

// A New Disk, and a disk set aside to recover from: a person asks for a
// fresh, empty disk in Settings, or the disk is damaged, and the disk there
// is set aside whole to recover from, under a name it never comes back by
// itself under — only recovered from and deleted by hand.

import Foundation
import Testing
@testable import VisorContainerCore
import VisorProtocol

extension EngineTests {
    /// A 2 KiB file whose ext4 superblock (at offset 1024) counts errors:
    /// DiskHeader.read calls it damaged.
    static func damagedDisk() -> Data {
        var bytes = [UInt8](repeating: 0, count: 2048)
        bytes[1024 + 0x38] = 0x53
        bytes[1024 + 0x39] = 0xEF
        bytes[1024 + 0x3A] = 1
        bytes[1024 + 0x194] = 9
        return Data(bytes)
    }

    @Test func aNewDiskStartsFreshAndSetsTheDiskAsideToRecoverFrom() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        try Data("what agents installed".utf8).write(to: rig.layout.rootfs)

        // Asked for: taken at the next start, not now.
        let after = await engine.newDisk()
        #expect(after.newDiskWanted)
        #expect(ContainerStatus(json: after.json)?.newDiskWanted == true)
        #expect(FileManager.default.fileExists(atPath: rig.layout.newDiskMarker.path))

        #expect(await engine.start().state == .running)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "rootfs \(UInt64(64) << 30)", "a fresh clone")
        #expect(!FileManager.default.fileExists(atPath: rig.layout.newDiskMarker.path), "the marker is gone")
        #expect(await engine.status().newDiskWanted == false)
        let kept = try #require(rig.layout.keptDisks().first)
        #expect(kept.recovery && kept.gib == 64)
        #expect(try Data(contentsOf: kept.file) == Data("what agents installed".utf8), "whole, to recover from")
        _ = await engine.stop()

        // It never comes back by itself for the same image and size.
        #expect(await engine.start().state == .running)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "rootfs \(UInt64(64) << 30)", "still a fresh disk")
        #expect(FileManager.default.fileExists(atPath: kept.file.path), "still set aside")
        _ = await engine.stop()
    }

    @Test func aNewDiskCanBeCalledOff() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        #expect(await engine.newDisk().newDiskWanted)
        #expect(await engine.newDisk().newDiskWanted == false, "the second call turns it off")
        #expect(!FileManager.default.fileExists(atPath: rig.layout.newDiskMarker.path))

        try Data("kept".utf8).write(to: rig.layout.rootfs)
        #expect(await engine.start().state == .running)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "kept", "the disk it has is kept")
        _ = await engine.stop()
    }

    @Test func aDamagedDiskIsSetAsideToRecoverFromOnASizeChange() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        try Self.damagedDisk().write(to: rig.layout.rootfs)

        let size = rig.configuration.withLock { $0.diskGiB }
        rig.change { $0.diskGiB = size * 2 }
        #expect(await engine.start().state == .running)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "rootfs \(UInt64(size * 2) << 30)", "a fresh, bigger disk")
        let kept = try #require(rig.layout.keptDisks().first { $0.gib == size })
        #expect(kept.recovery, "set aside to recover from, not deleted")
        #expect(try Data(contentsOf: kept.file) == Self.damagedDisk(), "whole")
        _ = await engine.stop()

        // Back to the old size: it does not come back by itself.
        rig.change { $0.diskGiB = size }
        #expect(await engine.start().state == .running)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "rootfs \(UInt64(size) << 30)", "a fresh disk, not the damaged one")
        #expect(FileManager.default.fileExists(atPath: kept.file.path), "still set aside to recover from")
        _ = await engine.stop()
    }

    @Test func aSoundDiskIsStillDeletedOnASizeChange() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        // No ext4 header: not damaged.
        try Data("plain".utf8).write(to: rig.layout.rootfs)

        let size = rig.configuration.withLock { $0.diskGiB }
        rig.change { $0.diskGiB = size * 2 }
        #expect(await engine.start().state == .running)
        #expect(rig.layout.keptDisks().isEmpty, "a sound disk on a size change is deleted, as before")
        _ = await engine.stop()
    }

    @Test func aDisksKeptOnReplaceSurvivesJSON() {
        var disk = ContainerDisk(journal: true, errors: 3)
        disk.keptOnReplace = true
        #expect(ContainerDisk(json: disk.json) == disk)
        #expect(ContainerDisk(json: ContainerDisk(journal: true).json)?.keptOnReplace == false)
    }
}

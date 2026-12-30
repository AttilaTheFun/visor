// A New Disk, and a disk set aside to recover from: a person asks for a
// fresh, empty disk in Settings, or the disk is damaged, and the disk there
// is set aside whole to recover from, under a name it never comes back by
// itself under — only recovered from and deleted by hand. The marker names
// the disk it was asked for, so it can't replace a later one; leaving a disk
// never writes over or moves onto another set-aside one.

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

    /// A file with a clean ext4 superblock, with a journal and no errors:
    /// DiskHeader.read calls it sound.
    static func soundDisk() -> Data {
        var bytes = [UInt8](repeating: 0, count: 2048)
        bytes[1024 + 0x38] = 0x53
        bytes[1024 + 0x39] = 0xEF
        bytes[1024 + 0x3A] = 1      // valid
        bytes[1024 + 0x5C] = 4      // has a journal (compat bit)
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
        let after = await engine.newDisk(wanted: true)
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

    @Test func askingForANewDiskTwiceOrCallingItOffChangesNothingEachTime() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        let marker = rig.layout.newDiskMarker

        #expect(await engine.newDisk(wanted: true).newDiskWanted)
        let armed = try Data(contentsOf: marker)
        #expect(await engine.newDisk(wanted: true).newDiskWanted, "asking again is still just wanted")
        #expect(try Data(contentsOf: marker) == armed, "the same marker, unchanged")
        #expect(await engine.newDisk(wanted: false).newDiskWanted == false)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(await engine.newDisk(wanted: false).newDiskWanted == false, "calling off again does nothing")

        // Called off, the disk it has is kept at the next start.
        try Data("kept".utf8).write(to: rig.layout.rootfs)
        #expect(await engine.start().state == .running)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "kept")
        _ = await engine.stop()
    }

    @Test func aNewDiskWithNoRecordStillSetsTheDiskAside() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        try Data("no record".utf8).write(to: rig.layout.rootfs)
        try FileManager.default.removeItem(at: rig.layout.rootfsRecord)

        _ = await engine.newDisk(wanted: true)
        #expect(await engine.start().state == .running)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "rootfs \(UInt64(64) << 30)", "a fresh disk")
        let kept = try #require(rig.layout.keptDisks().first)
        #expect(kept.recovery, "set aside to recover from, not deleted")
        #expect(try Data(contentsOf: kept.file) == Data("no record".utf8), "whole")
        _ = await engine.stop()
    }

    @Test func aDamagedDiskWithABrokenRecordIsSetAsideOnASizeChange() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        try Self.damagedDisk().write(to: rig.layout.rootfs)
        try Data("{ not json".utf8).write(to: rig.layout.rootfsRecord)

        let size = rig.configuration.withLock { $0.diskGiB }
        rig.change { $0.diskGiB = size * 2 }
        #expect(await engine.start().state == .running)
        let kept = try #require(rig.layout.keptDisks().first { $0.recovery })
        #expect(try Data(contentsOf: kept.file) == Self.damagedDisk(), "set aside to recover from, not deleted")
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

    @Test func aDiskWithNoReadableHeaderButRealSizeIsSetAsideOnASizeChange() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        // A real-sized file with no ext4 superblock: the worst damage there is.
        try Data(count: 2 << 20).write(to: rig.layout.rootfs)

        let size = rig.configuration.withLock { $0.diskGiB }
        rig.change { $0.diskGiB = size * 2 }
        #expect(await engine.start().state == .running)
        #expect(rig.layout.keptDisks().contains { $0.recovery }, "set aside to recover from, not deleted")
        _ = await engine.stop()
    }

    @Test func aSoundDiskIsStillDeletedOnASizeChange() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        // No ext4 header: not damaged (DiskHeader.read is nil).
        try Data("plain".utf8).write(to: rig.layout.rootfs)

        let size = rig.configuration.withLock { $0.diskGiB }
        rig.change { $0.diskGiB = size * 2 }
        #expect(await engine.start().state == .running)
        #expect(rig.layout.keptDisks().isEmpty, "a sound disk on a size change is deleted, as before")
        _ = await engine.stop()
    }

    /// A New Disk, and a change to an image whose disk was set aside earlier,
    /// before the next start: a fresh one runs beside the earlier kept disk,
    /// and leaving that fresh one later (a name clash on the kept folder)
    /// neither throws nor writes over the earlier disk's record.
    @Test func aNewDiskDoesNotClashWithAnEarlierKeptDiskOfTheSameImage() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        let other = ImageDigest("sha256:" + String(repeating: "cd", count: 32))!
        await rig.assets.setDigests(other.reference(), [other.value])
        func use(_ image: ImageDigest) async -> ContainerStatus {
            rig.change { $0.image = image; $0.imageChosen = true }
            return await engine.restart()
        }
        _ = await engine.start()
        #expect(await use(other).image == other.value)
        #expect(await use(AssetsTests.image).image == AssetsTests.image.value)
        // kept/<other>-64 is here now, and the container runs on its ab disk.
        let otherKept = try #require(rig.layout.keptDisks().first { $0.image == other })
        let recordBefore = try Data(contentsOf: ContainerLayout.record(ofKept: otherKept.file))

        // Arm a New Disk, then switch to `other`, which already has a kept disk.
        _ = await engine.newDisk(wanted: true)
        let armed = await use(other)
        #expect(armed.state == .running && armed.image == other.value, "a fresh other runs: \(armed.errors)")
        #expect(FileManager.default.fileExists(atPath: otherKept.file.path), "the earlier other disk is untouched")
        #expect(try Data(contentsOf: ContainerLayout.record(ofKept: otherKept.file)) == recordBefore, "its record wasn't written over")

        // Leaving that fresh other for ab must not fail on the name clash.
        let back = await use(AssetsTests.image)
        #expect(back.state == .running, "no clash failure: \(back.errors)")
        #expect(try Data(contentsOf: ContainerLayout.record(ofKept: otherKept.file)) == recordBefore, "still intact")
        _ = await engine.stop()
    }

    @Test func aDiskWhoseHeaderCantBeReadIsSaidDamagedAndKept() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        try Data(count: 2 << 20).write(to: rig.layout.rootfs)
        await engine.lookAtDisk(mounted: false)
        let disk = try #require(await engine.status().disk)
        #expect(disk.unreadable && disk.isSuspect && disk.keptOnReplace)
        #expect(disk.warning == "Its disk may be damaged: its header can't be read.")
    }

    @Test func aTinyFileIsNotTakenForADamagedDisk() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        try Data("tiny".utf8).write(to: rig.layout.rootfs)
        await engine.lookAtDisk(mounted: false)
        #expect(await engine.status().disk == nil, "a few bytes aren't a disk, so nothing is said")
    }

    /// What the status says of a disk (keptOnReplace) and what leaveRootfs
    /// really does on a replace must agree, for every header case.
    @Test func theStatusAndLeavingAgreeForEachHeaderCase() async throws {
        func check(_ name: String, content: Data, kept expectedKept: Bool) async throws {
            let rig = try await rig()
            defer { rig.remove() }
            let engine = rig.engine()
            _ = await engine.start()
            _ = await engine.stop()
            try content.write(to: rig.layout.rootfs)
            // What the status says.
            await engine.lookAtDisk(mounted: false)
            let saysKept = await engine.status().disk?.keptOnReplace ?? false
            #expect(saysKept == expectedKept, "\(name): status keptOnReplace is \(saysKept)")
            // What leaving really does, on a size change.
            let size = rig.configuration.withLock { $0.diskGiB }
            rig.change { $0.diskGiB = size * 2 }
            #expect(await engine.start().state == .running, "\(name)")
            let setAside = rig.layout.keptDisks().contains { $0.recovery }
            #expect(setAside == saysKept, "\(name): status and leaving agree (\(setAside) vs \(saysKept))")
            _ = await engine.stop()
        }
        try await check("unreadable and real-sized", content: Data(count: 2 << 20), kept: true)
        try await check("unreadable and tiny", content: Data("tiny".utf8), kept: false)
        try await check("sound", content: Self.soundDisk(), kept: false)
    }

    @Test func aDisksKeptOnReplaceAndUnreadableSurviveJSON() {
        var disk = ContainerDisk(journal: true, errors: 3)
        disk.keptOnReplace = true
        #expect(ContainerDisk(json: disk.json) == disk)
        #expect(ContainerDisk(json: ContainerDisk(journal: true).json)?.keptOnReplace == false)
        let unreadable = ContainerDisk(journal: false, unreadable: true, keptOnReplace: true)
        #expect(ContainerDisk(json: unreadable.json) == unreadable)
        #expect(ContainerDisk(json: ContainerDisk(journal: true).json)?.unreadable == false)
    }
}

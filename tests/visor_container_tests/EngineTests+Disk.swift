// The disk of a container looked after: written out while it runs, and what
// its header says of it in the status and the log.

import Foundation
import Synchronization
import Testing
@testable import VisorContainerCore
import VisorProtocol

extension EngineTests {
    /// An ext4's first 2 KiB, as far as DiskHeader reads them.
    private static func disk(state: UInt8, compat: UInt8 = 0, incompat: UInt8 = 0, errors: UInt8 = 0, written: UInt8 = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: 2048)
        bytes[1024 + 0x38] = 0x53
        bytes[1024 + 0x39] = 0xEF
        bytes[1024 + 0x3A] = state
        bytes[1024 + 0x30] = written
        bytes[1024 + 0x5C] = compat
        bytes[1024 + 0x60] = incompat
        bytes[1024 + 0x194] = errors
        return Data(bytes)
    }

    @Test func aRunningContainersDiskIsWrittenOutAndAStoppedOnesIsnt() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        await engine.writeOutDisk()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await engine.writeOutDisk()
        await engine.writeOutDisk()
        #expect(await machine.ending == ["written out", "written out"])
        _ = await engine.stop()
        let ended = await machine.ending
        await engine.writeOutDisk()
        #expect(await machine.ending == ended)
    }

    @Test func aWriteOutThatFailsIsSaidOnceAndTriedLessOften() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setWriteOutFails(true)
        await engine.writeOutDisk()
        await engine.writeOutDisk()
        #expect(await machine.ending.count == 1, "not again at once")
        rig.advance(minutes: 6)
        await engine.writeOutDisk()
        #expect(await machine.ending.count == 2)
        #expect(await engine.status().errors.filter { $0.contains("while it runs") }.count == 1)
        await machine.setWriteOutFails(false)
        rig.advance(minutes: 6)
        await engine.writeOutDisk()
        await engine.writeOutDisk()
        #expect(await machine.ending.count == 4, "as often as before once one worked")
        _ = await engine.stop()
    }

    @Test func aDiskWithErrorsIsSaidAndStartedAllTheSame() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let said = Mutex<[String]>([])
        let engine = rig.engine(log: { line in said.withLock { $0.append(line) } })
        _ = await engine.start()
        _ = await engine.stop()
        try Self.disk(state: 1).write(to: rig.layout.rootfs)
        #expect(await engine.start().disk == ContainerDisk(journal: false))
        #expect(await engine.status().disk?.warning == nil)

        // Mounted, it's never "clean": only its errors count.
        try Self.disk(state: 0).write(to: rig.layout.rootfs)
        await engine.lookAtDisk()
        #expect(await engine.status().disk?.warning == nil)
        try Self.disk(state: 2, errors: 3).write(to: rig.layout.rootfs)
        await engine.lookAtDisk()
        await engine.lookAtDisk()
        let status = await engine.status()
        #expect(status.disk?.warning == "Its disk is damaged: Linux has found 3 errors on it.")
        #expect(ContainerStatus(json: status.json) == status)
        #expect(said.withLock { $0.filter { $0.contains("3 errors on it") }.count } == 1, "said once")

        _ = await engine.stop()
        let again = await engine.start()
        #expect(again.state == .running)
        #expect(again.disk?.errors == 3 && again.disk?.foundMounted == true)
        #expect(try Data(contentsOf: rig.layout.rootfs) == Self.disk(state: 2, errors: 3), "never repaired")
        _ = await engine.stop()
    }

    @Test func aDiskThatWasntUnmountedIsSuspectOnlyWithoutAJournal() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        try Self.disk(state: 0).write(to: rig.layout.rootfs)
        #expect(await engine.start().disk?.warning?.hasPrefix("Its disk may be damaged: ") == true)
        _ = await engine.stop()
        try Self.disk(state: 1, compat: 4, incompat: 4).write(to: rig.layout.rootfs)
        let status = await engine.start()
        #expect(status.disk == ContainerDisk(journal: true, foundMounted: true))
        #expect(status.disk?.warning == nil, "its journal puts it in order")
        _ = await engine.stop()
    }

    /// Its shared folder, and what its owner was told.
    private func noticeRig() async throws -> (rig: Rig, shared: URL, told: @Sendable () -> [String], engine: @Sendable () -> ContainerEngine) {
        let rig = try await rig()
        let shared = rig.root.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let told = Told()
        return (rig, shared, { told.words.withLock { $0 } }, {
            rig.engine(sessionsOnHost: shared.path, tellOwner: { words in told.words.withLock { $0.append(words) } })
        })
    }

    private final class Told: Sendable { let words = Mutex<[String]>([]) }

    private func lines(_ shared: URL) -> [Substring] {
        ((try? String(contentsOf: shared.appendingPathComponent("container-disk.log"), encoding: .utf8)) ?? "").split(separator: "\n")
    }

    @Test func theOwnerIsToldOnceOfADisksFirstError() async throws {
        let (rig, shared, told, make) = try await noticeRig()
        defer { rig.remove() }
        let engine = make()
        _ = await engine.start()
        #expect(told().isEmpty && lines(shared).isEmpty)
        try Data(count: 2 << 20).write(to: rig.layout.rootfs)
        await engine.lookAtDisk()
        await engine.lookAtDisk()
        #expect(told().count == 1 && lines(shared).count == 1, "its header can't be read")
        try Self.disk(state: 2, errors: 1).write(to: rig.layout.rootfs)
        await engine.lookAtDisk()
        try Self.disk(state: 2, errors: 5).write(to: rig.layout.rootfs)
        await engine.lookAtDisk()
        _ = await engine.stop()
        #expect(told() == Array(repeating: "The Sessions container's disk is damaged. Copy what matters on it to a shared folder, "
                                    + "then choose New Disk in Visor's Settings.", count: 2), "its errors are news all the same")
        #expect(lines(shared).count == 2 && lines(shared).last?.hasSuffix(" visor-sessions: Its disk is damaged: Linux has found 1 error on it.") == true)

        // Visor started again: kept in the disk's record.
        let again = make()
        _ = await again.start()
        _ = await again.stop()
        #expect(told().count == 2 && lines(shared).count == 2)

        // Another disk: its own first error is news.
        _ = await again.newDisk(wanted: true)
        _ = await again.start()
        try Self.disk(state: 2, errors: 1).write(to: rig.layout.rootfs)
        await again.lookAtDisk()
        #expect(told().count == 3 && lines(shared).count == 3)
        _ = await again.stop()
    }

    @Test func theOwnerIsToldOfEachTimeADiskWasntUnmounted() async throws {
        let (rig, shared, told, make) = try await noticeRig()
        defer { rig.remove() }
        let engine = make()
        _ = await engine.start()
        _ = await engine.stop()
        try Self.disk(state: 1, compat: 4, incompat: 4, written: 1).write(to: rig.layout.rootfs)
        await engine.lookAtDisk(mounted: false)
        #expect(told().isEmpty, "a stop's look: its next start says it")
        for _ in 0..<2 {
            #expect(await engine.start().state == .running, "started all the same")
            _ = await engine.stop()
        }
        #expect(told() == ["The Sessions container's disk wasn't closed cleanly, and its journal puts it in order. "
                               + "If its files seem wrong, copy what matters on it to a shared folder first, then choose New Disk in Visor's Settings."])
        try Self.disk(state: 0, written: 2).write(to: rig.layout.rootfs)
        _ = await engine.start()
        #expect(told().count == 2 && told().last?.contains("may be damaged") == true, "another time, without a journal")
        #expect(lines(shared).count == 2)
        _ = await engine.stop()
    }

    /// A boot that failed with the read-only disks had the container's own
    /// disk mounted: Visor's doing, and no news to its owner.
    @Test func theOwnerIsntToldOfADiskAFailedBootLeft() async throws {
        let (rig, shared, told, make) = try await noticeRig()
        defer { rig.remove() }
        let engine = make()
        let disk = try aDisk(rig, at: "/opt/data")
        rig.change { $0.readOnlyDisks = [disk] }
        await rig.machines.setFailsWithDisks(true)
        await rig.machines.setRootfsLeft(Self.disk(state: 1, compat: 4, incompat: 4, written: 1))
        #expect(await engine.start().state == .running)
        #expect(await engine.status().disk?.foundMounted == true, "the start again found it so")
        #expect(told().isEmpty && lines(shared).isEmpty, "\(told())")
        _ = await engine.stop()

        // Cut off later, while it ran: that is news.
        try Self.disk(state: 1, compat: 4, incompat: 4, written: 2).write(to: rig.layout.rootfs)
        rig.change { $0.readOnlyDisks = [] }
        _ = await engine.start()
        #expect(told().count == 1 && lines(shared).count == 1)
        _ = await engine.stop()

        // Without a journal its files may be wrong, whoever left it so.
        rig.change { $0.readOnlyDisks = [disk] }
        await rig.machines.setRootfsLeft(Self.disk(state: 0, written: 3))
        try Self.disk(state: 1).write(to: rig.layout.rootfs)
        _ = await engine.start()
        #expect(told().count == 2 && told().last?.contains("may be damaged") == true)
        _ = await engine.stop()
    }

    /// Errors are news whoever mounted the disk: there before the boot that
    /// fails, or found by it.
    @Test(arguments: [true, false]) func aFailedBootDoesntHideTheDisksErrors(before: Bool) async throws {
        let (rig, shared, told, make) = try await noticeRig()
        defer { rig.remove() }
        let engine = make()
        _ = await engine.start()
        _ = await engine.stop()
        let disk = try aDisk(rig, at: "/opt/data")
        rig.change { $0.readOnlyDisks = [disk] }
        await rig.machines.setFailsWithDisks(true)
        let damaged = Self.disk(state: 1, compat: 4, incompat: 4, errors: 3, written: 1)
        try (before ? damaged : Self.disk(state: 1, compat: 4)).write(to: rig.layout.rootfs)
        await rig.machines.setRootfsLeft(damaged)
        #expect(await engine.start().state == .running)
        #expect(told().count == 1 && told().first?.contains("disk is damaged") == true, "\(told())")
        #expect(lines(shared).count == 1 && lines(shared).first?.contains("3 errors on it") == true)
        _ = await engine.stop()
    }

    /// What a failed boot left is passed over for that one write of its
    /// superblock, by this Visor and the next.
    @Test func aRealCutOffAfterAFailedBootIsAnnounced() async throws {
        let (rig, shared, told, make) = try await noticeRig()
        defer { rig.remove() }
        let engine = make()
        let disk = try aDisk(rig, at: "/opt/data")
        rig.change { $0.readOnlyDisks = [disk] }
        await rig.machines.setFailsWithDisks(true)
        await rig.machines.setRootfsLeft(Self.disk(state: 1, compat: 4, incompat: 4, written: 1))
        _ = await engine.start()
        _ = await engine.stop()
        rig.change { $0.readOnlyDisks = [] }
        // A good start and a clean stop.
        try Self.disk(state: 1, compat: 4, written: 2).write(to: rig.layout.rootfs)
        let next = make()
        _ = await next.start()
        _ = await next.stop()
        #expect(told().isEmpty && lines(shared).isEmpty, "\(told())")
        // Then cut off while it ran.
        try Self.disk(state: 1, compat: 4, incompat: 4, written: 3).write(to: rig.layout.rootfs)
        let last = make()
        _ = await last.start()
        #expect(told().count == 1 && told().first?.contains("wasn't closed cleanly") == true, "\(told())")
        #expect(lines(shared).count == 1)
        _ = await last.stop()
    }

    /// The shared folder is the agents' to write in.
    @Test func theDisksLineNeverGoesThroughALink() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let other = folder.appendingPathComponent("other"), log = folder.appendingPathComponent("log")
        try Data("mine".utf8).write(to: other)
        try FileManager.default.createSymbolicLink(at: log, withDestinationURL: other)
        #expect(throws: (any Error).self) { try ContainerEngine.addLine("x\n", to: log.path) }
        try FileManager.default.removeItem(at: log)
        try FileManager.default.linkItem(at: other, to: log)
        #expect(throws: (any Error).self) { try ContainerEngine.addLine("x\n", to: log.path) }
        try FileManager.default.removeItem(at: log)
        #expect(mkfifo(log.path, 0o600) == 0)
        #expect(throws: (any Error).self) { try ContainerEngine.addLine("x\n", to: log.path) }
        #expect(try String(contentsOf: other, encoding: .utf8) == "mine")
        try FileManager.default.removeItem(at: log)
        try ContainerEngine.addLine("x\n", to: log.path)
        try ContainerEngine.addLine("y\n", to: log.path)
        #expect(try String(contentsOf: log, encoding: .utf8) == "x\ny\n")
    }

    @Test func aDisksErrorsAreCountedInWords() {
        let time: (Double) -> String = { "at \(Int($0))" }
        #expect(ContainerDisk(journal: true).errorsSaid(time) == "Disk errors: none")
        let damaged = ContainerDisk(journal: true, errors: 3, firstError: 1, lastError: 9)
        #expect(damaged.errorsSaid(time) == "Disk errors: 3, first at 1, last at 9")
        #expect(ContainerDisk(json: damaged.json) == damaged)
        #expect(ContainerDisk(journal: false, unreadable: true).errorsSaid(time) == nil)
    }
}

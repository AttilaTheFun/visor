// The disk of a container looked after: written out while it runs, and what
// its header says of it in the status and the log.

import Foundation
import Synchronization
import Testing
@testable import VisorContainerCore
import VisorProtocol

extension EngineTests {
    /// An ext4's first 2 KiB, as far as DiskHeader reads them.
    private static func disk(state: UInt8, compat: UInt8 = 0, incompat: UInt8 = 0, errors: UInt8 = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: 2048)
        bytes[1024 + 0x38] = 0x53
        bytes[1024 + 0x39] = 0xEF
        bytes[1024 + 0x3A] = state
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
}

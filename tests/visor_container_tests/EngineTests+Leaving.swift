// The container ended with its disk whole: written out before its processes
// end and after, then unmounted, each step taken whatever the one before
// did; before Visor's own process ends too, which starts it no more; and a
// new disk never made from a copy without a journal.

import Foundation
import Synchronization
import Testing
@testable import VisorContainerCore
import VisorProtocol

extension EngineTests {
    @Test func aStopWritesItsDiskOutBeforeItsProcessesEndAndAfter() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        _ = await engine.stop()
        #expect(await machine.ending == ["written out", "processes ended", "written out", "stopped"])
        #expect(await engine.status().errors.isEmpty)
    }

    @Test func aFailedUnmountIsSaidAndAllWasWrittenBefore() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setStopFails(true)
        let status = await engine.stop()
        #expect(await machine.ending == ["written out", "processes ended", "written out", "stopped"])
        #expect(status.state == .stopped)
        #expect(status.errors.contains { $0.hasPrefix("its disk wasn't unmounted, though all was written to it: ") }, "\(status.errors)")
    }

    @Test func aDiskThatCantBeWrittenOutDoesntKeepItFromStopping() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setWriteOutFails(true)
        let status = await engine.stop()
        #expect(await machine.stopped)
        #expect(status.errors.contains { $0.hasPrefix("its disk couldn't be written out") }, "\(status.errors)")
    }

    @Test func leavingStopsItWithoutHoldingItAndStartsItNoMore() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await engine.leave(soon: false)
        #expect(await machine.ending == ["written out", "processes ended", "written out", "stopped"])
        #expect(await engine.status().held == nil, "its sessions carry on at the next start")
        // An agent's end, or a client, asks for it meanwhile.
        await #expect(throws: ContainerEngineError.leaving) { _ = try await engine.exec(ContainerExec(id: "late", arguments: ["true"])) }
        #expect(await rig.machines.boots.count == 1)
    }

    @Test func leavingGivesUpOnAContainerThatDoesntStopAndSaysSo() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let said = Mutex<[String]>([])
        let engine = rig.engine(log: { line in said.withLock { $0.append(line) } })
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setStopHangs(true)
        let began = ContinuousClock.now
        let short = Duration.milliseconds(100)
        await engine.leave(limits: .init(write: short, processes: short, writeAgain: short, stop: short))
        #expect(ContinuousClock.now - began < .seconds(5))
        #expect(await machine.ending.prefix(3) == ["written out", "processes ended", "written out"])
        #expect(said.withLock { $0 }.contains { $0.contains("its disk wasn't unmounted, though all was written to it") })
        #expect(said.withLock { $0 }.contains { $0.contains(ContainerEngineError.diskInUse.description) }, "its VM stays, and that is logged too")
    }

    /// A quit, or a TERM, during a Stop: the one stop goes on in its own
    /// times, though the quit's (or TERM's) would be over long before.
    @Test func anEndDuringASlowStopWaitsForItsUnmount() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setStopTakes(.seconds(2))
        await machine.setGoneAfter(.milliseconds(100))
        let stopping = Task { await engine.stop() }
        while await !machine.ending.contains("stopped") { try await Task.sleep(for: .milliseconds(10)) }
        let short = ContainerEngine.EndLimits(write: .zero, processes: .zero, writeAgain: .zero, stop: .milliseconds(10))
        async let quit: Void = engine.leave(limits: short)
        async let term: Void = engine.leave(limits: short)
        _ = await (quit, term)
        #expect(await machine.isGone(), "unmounted, and its VM gone, before either returns")
        #expect(await machine.ending == ["written out", "processes ended", "written out", "stopped"], "one stop, not two")
        _ = await stopping.value
        #expect(await engine.status().errors.isEmpty)
    }

    /// Only the wait for its processes is shortened.
    @Test func anEndDuringAStopShortensTheWaitForItsProcessesAlone() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setProcessesHang(true)
        await machine.setStopTakes(.milliseconds(500))
        let began = ContinuousClock.now
        let stopping = Task { await engine.stop() }
        while await !machine.ending.contains("processes ended") { try await Task.sleep(for: .milliseconds(10)) }
        await engine.leave(limits: .init(write: .zero, processes: .milliseconds(200), writeAgain: .zero, stop: .zero))
        #expect(ContinuousClock.now - began < .seconds(8), "not the ten seconds a Stop gives them")
        #expect(await machine.ending == ["written out", "processes ended", "written out", "stopped"])
        #expect(await machine.isGone())
        _ = await stopping.value
        let errors = await engine.status().errors
        #expect(errors == ["its processes couldn't be ended: given up on, as Visor is ending"], "\(errors)")
    }

    /// Said after every stop, clean or not, or not known.
    @Test func eachStopSaysHowTheDiskWasLeft() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let said = Mutex<[String]>([])
        let engine = rig.engine(log: { line in said.withLock { $0.append(line) } })
        func left(_ disk: Data) async throws -> [String] {
            _ = await engine.start()
            said.withLock { $0 = [] }
            try disk.write(to: rig.layout.rootfs)
            _ = await engine.stop()
            return said.withLock { $0 }.filter { $0.contains("its disk is") || $0.contains("its disk was left") }
        }
        #expect(try await left(Self.disk(state: 1, compat: 4)) == ["container visor-sessions: its disk is clean, with a journal"])
        #expect(try await left(Self.disk(state: 1, compat: 4, incompat: 4))
            == ["container visor-sessions: warning: its disk is not unmounted cleanly, with a journal"])
        #expect(try await left(Data(count: 2 << 20))
            == ["container visor-sessions: warning: how its disk was left isn't known: its header can't be read"])
        _ = await engine.start()
        await rig.machines.last?.setStaysThere(true)
        said.withLock { $0 = [] }
        _ = await engine.stop()
        #expect(said.withLock { $0 }.contains("container visor-sessions: warning: how its disk was left isn't known: its VM is still there"))
    }

    /// Two containers stop side by side as Visor ends: each line says whose
    /// it is.
    @Test func everyLineOfAStopNamesItsContainer() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        for (name, folder) in [(ContainerEngine.name, ContainerLayout.sessions), (ContainerEngine.adminName, ContainerLayout.admin)] {
            let said = Mutex<[String]>([])
            let engine = rig.engine(name: name, container: folder, log: { line in said.withLock { $0.append(line) } })
            _ = await engine.start()
            said.withLock { $0 = [] }
            try Self.disk(state: 1, compat: 4).write(to: rig.layout(folder).rootfs)
            await engine.leave(soon: false)
            let lines = said.withLock { $0 }
            #expect(lines.count >= 5 && lines.allSatisfy { $0.hasPrefix("container \(name): ") }, "\(lines)")
        }
    }

    /// The app waits longer for its server (VisorServer.quitLimit, 240
    /// seconds) than the slowest stop takes.
    @Test func theAppsQuitOutlastsTheSlowestStop() {
        #expect(ContainerEngine.EndLimits.stopping.all + ContainerEngine.Context.goneLimit + .seconds(1) < .seconds(240))
    }

    /// Gigabytes not written yet can outlast the first write-out: the steps
    /// after it are taken all the same.
    @Test func aWriteOutThatOutlastsItsLimitIsSaidAndTheRestIsDone() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let said = Mutex<[String]>([])
        let engine = rig.engine(log: { line in said.withLock { $0.append(line) } })
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setHangingWriteOuts(1)
        await engine.leave(limits: .init(write: .milliseconds(100), processes: .seconds(5), writeAgain: .seconds(5), stop: .seconds(5)))
        #expect(await machine.ending == ["written out", "processes ended", "written out", "stopped"])
        #expect(await machine.stopped)
        let lines = said.withLock { $0 }
        #expect(lines.contains { $0.contains("its disk couldn't be written out: no answer within") }, "\(lines)")
        #expect(lines.contains { $0.contains("what its processes left written out in ") }, "how long it took: \(lines)")
        #expect(lines.contains { $0.contains("its disk unmounted in ") })
    }

    /// The times there are: an update's watch gives the app 240 seconds while
    /// it stops its containers, launchd 60 after a TERM, or 30.
    @Test func leavingEndsBeforeAnyoneKillsVisor() {
        #expect(ContainerEngine.EndLimits.leaving.all == .seconds(150))
        #expect(ContainerEngine.EndLimits.leavingSoon.all == .seconds(20))
        // The moment its VM has to be gone comes on top, and one second.
        let gone = ContainerEngine.Context.goneLimit + .seconds(1)
        #expect(ContainerEngine.EndLimits.leavingSoon.all + gone < .seconds(30))
        #expect(ContainerEngine.EndLimits.leavingInAMinute.all + gone == .seconds(54))
        #expect(ContainerEngine.EndLimits.leaving.all + gone < .seconds(240))
        // The longer ones only where launchd says it gives the minute.
        for grace in [nil, 5, 30, 45, 59] {
            #expect(ContainerEngine.EndLimits.onTerm(grace: grace).all == .seconds(20), "\(grace ?? -1)")
        }
        #expect(ContainerEngine.EndLimits.onTerm(grace: 60).all == .seconds(48))
    }

    /// A VM that doesn't end may still write to the disk: no second one is
    /// ever started on it, and that is said until it's gone.
    @Test func aVMThatDoesntEndKeepsTheDiskToItself() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setStaysThere(true)
        _ = await engine.stop()
        let status = await engine.start()
        #expect(status.state == .stopped && status.held == "its last VM hasn't let go of its disk")
        #expect(status.errors.last == ContainerEngineError.diskInUse.description)
        await #expect(throws: ContainerEngineError.diskInUse) { _ = try await engine.exec(ContainerExec(id: "x", arguments: ["true"])) }
        #expect(await rig.machines.boots.count == 1)
        await machine.setStaysThere(false)
        #expect(await engine.start().state == .running)
        #expect(await rig.machines.boots.count == 2)
        #expect(await rig.machines.bootsOnAMountedDisk == 0)
        _ = await engine.stop()
    }

    /// Its own stop fails without ending its VM, and would each time.
    @Test func aVMWhoseStopFailsIsCutOffAndTheDiskFree() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setStaysThere(true)
        await machine.setStopFails(true)
        let status = await engine.stop()
        #expect(await machine.cutOffs == 1)
        #expect(await machine.ending.last == "stopped", "only after its own stop")
        #expect(status.errors.contains { $0.hasPrefix("its disk wasn't unmounted") }, "said all the same: \(status.errors)")
        #expect(await engine.start().state == .running)
        #expect(await rig.machines.bootsOnAMountedDisk == 0)
        _ = await engine.stop()
        #expect(await rig.machines.last?.cutOffs == 0, "never one that stops by itself")
    }

    @Test func aVMThatCantBeCutOffKeepsTheDiskToItself() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setStaysThere(true)
        await machine.setStopFails(true)
        await machine.setCutOffFails(true)
        _ = await engine.stop()
        #expect(await engine.start().held == "its last VM hasn't let go of its disk")
        #expect(await rig.machines.boots.count == 1)
    }

    /// Given up on, its stop throws too: it may be writing yet, and isn't cut off.
    @Test func aStopGivenUpOnIsNotCutOff() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setStaysThere(true)
        await machine.setStopFails(true)
        await machine.setStopTakes(.seconds(60))
        let short = Duration.milliseconds(100)
        await engine.leave(limits: .init(write: short, processes: short, writeAgain: short, stop: short))
        // Its stop ends once it's cancelled.
        for _ in 0..<100 where await !machine.stopped { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await machine.stopped)
        #expect(await machine.cutOffs == 0)
    }

    /// A Restart ends its agents, whose sessions ask for it again at once.
    @Test func aStartWaitsForTheStopUnderWay() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let first = try #require(await rig.machines.last)
        await first.setStopTakes(.milliseconds(300))
        async let stopped = engine.stop()
        while await first.ending.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let execution = try await engine.exec(ContainerExec(id: "meanwhile", arguments: ["true"]))
        #expect(await rig.machines.boots.count == 2)
        #expect(await rig.machines.bootsOnAMountedDisk == 0)
        #expect(await engine.running == ["meanwhile"], "the stop took nothing of the next start's with it")
        _ = await stopped
        _ = execution
        _ = await engine.stop()
    }

    @Test func leavingWaitsForAStopUnderWay() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        await machine.setStopTakes(.milliseconds(300))
        async let stopped = engine.stop()
        while await machine.ending.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        await engine.leave(soon: false)
        #expect(await machine.stopped)
        _ = await stopped
    }

    /// A start that failed halfway may leave its VM, with the disk.
    @Test func aFailedBootWhoseVMStaysKeepsTheDiskToItself() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        await rig.machines.setFailsHalfway(true)
        let failed = await engine.start()
        #expect(failed.state == .stopped)
        #expect(failed.errors.contains { $0.contains("the fake VM wouldn't boot") }, "why it failed: \(failed.errors)")
        await rig.machines.setFailsHalfway(nil)
        let refused = await engine.start()
        #expect(refused.state == .stopped && refused.held == "its last VM hasn't let go of its disk")
        #expect(await rig.machines.boots.count == 1)
        await rig.machines.last?.setStaysThere(false)
        #expect(await engine.start().state == .running)
        #expect(await rig.machines.boots.count == 2)
        _ = await engine.stop()
    }

    @Test func aFailedBootWhoseVMEndedIsTriedAgain() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        await rig.machines.setFailsHalfway(false)
        #expect(await engine.start().held == nil)
        await rig.machines.setFailsHalfway(nil)
        #expect(await engine.start().state == .running)
        _ = await engine.stop()
    }

    /// The VM may say it's ended a moment after its stop returned.
    @Test func aVMThatEndsAMomentLaterIsWaitedFor() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        await rig.machines.last?.setGoneAfter(.milliseconds(150))
        let status = await engine.restart()
        #expect(status.state == .running && status.held == nil && status.errors.isEmpty, "\(status.errors)")
        _ = await engine.stop()
    }

    @Test func oneThatDoesntRunHasNothingToLeave() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        await engine.leave(soon: false)
        #expect(await rig.machines.boots.isEmpty)
    }

    /// One from before 0.114, in templates/ itself, is left where it is and
    /// not cloned; a disk already made from one stays in use.
    @Test func aCopyWithoutAJournalIsNeverClonedAgain() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let layout = rig.layout
        let old = layout.templates.appendingPathComponent("\(AssetsTests.image.hex)-64.ext4")
        try FileManager.default.createDirectory(at: layout.templates, withIntermediateDirectories: true)
        try Data("without a journal".utf8).write(to: old)
        let engine = rig.engine()
        _ = await engine.start()
        #expect(try String(contentsOf: layout.rootfs, encoding: .utf8) == "rootfs \(UInt64(64) << 30)")
        #expect(try String(contentsOf: old, encoding: .utf8) == "without a journal", "left alone")
        _ = await engine.stop()

        try Data("in use".utf8).write(to: layout.rootfs)
        _ = await engine.start()
        #expect(try String(contentsOf: layout.rootfs, encoding: .utf8) == "in use")
        _ = await engine.stop()
    }

    /// Its disk and record moved out by hand while it's stopped: it gets a
    /// new one, of the size set.
    @Test func aDiskMovedAwayIsReplacedByANewOneOfTheSizeSet() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.diskGiB = 256 }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        let layout = rig.layout, aside = rig.root.appendingPathComponent("aside", isDirectory: true)
        try Data("damaged".utf8).write(to: layout.rootfs)
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        for file in [layout.rootfs, layout.rootfsRecord] {
            try FileManager.default.moveItem(at: file, to: aside.appendingPathComponent(file.lastPathComponent))
        }
        #expect(await engine.start().state == .running)
        #expect(try String(contentsOf: layout.rootfs, encoding: .utf8) == "rootfs \(UInt64(256) << 30)")
        #expect(try String(contentsOf: aside.appendingPathComponent("rootfs.ext4"), encoding: .utf8) == "damaged")
        _ = await engine.stop()
    }

    /// Unpacking an image takes minutes: the status and the log say so, and
    /// nothing gives up on it.
    @Test func aStartThatUnpacksItsImageSaysSo() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let said = Mutex<[String]>([])
        let engine = rig.engine(log: { line in said.withLock { $0.append(line) } })
        let during = Mutex<ContainerStatus?>(nil)
        await rig.assets.setWhileUnpacking {
            let status = await engine.status()
            during.withLock { $0 = status }
        }
        _ = await engine.start()
        let status = try #require(during.withLock { $0 })
        #expect(status.state == .starting && status.preparing?.hasPrefix("Preparing its image") == true)
        #expect(ContainerStatus(json: status.json) == status)
        #expect(await engine.status().preparing == nil)
        _ = await engine.stop()
        said.withLock { $0 = [] }
        _ = await engine.start()
        #expect(!said.withLock { $0 }.contains { $0.contains("preparing its image") }, "it's there now")
        _ = await engine.stop()
    }

    @Test func aDisksHeaderSaysHowItWasLeft() throws {
        func block(state: UInt8, compat: UInt8 = 0, incompat: UInt8 = 0, errors: UInt8 = 0, first: [UInt8] = [0, 0, 0, 0],
                   last: UInt8 = 0) -> Data {
            var bytes = [UInt8](repeating: 0, count: 1024)
            bytes[0x38] = 0x53
            bytes[0x39] = 0xEF
            bytes[0x3A] = state
            bytes[0x5C] = compat
            bytes[0x60] = incompat
            bytes[0x194] = errors
            bytes[0x1CC] = last
            for (at, byte) in first.enumerated() { bytes[0x198 + at] = byte }
            return Data(bytes)
        }
        let clean = try #require(DiskHeader(superblock: block(state: 1)))
        #expect(clean.clean && !clean.hasJournal && clean.errors == 0 && clean.firstError == nil)
        let cut = try #require(DiskHeader(superblock: block(state: 0)))
        #expect(!cut.clean)
        let replays = try #require(DiskHeader(superblock: block(state: 1, compat: 4, incompat: 4)))
        #expect(replays.hasJournal && !replays.clean, "its journal has something to replay")
        let damaged = try #require(DiskHeader(superblock: block(state: 3, errors: 87, first: [1, 0, 0, 0], last: 9)))
        #expect(damaged.clean && damaged.errors == 87 && damaged.firstError == Date(timeIntervalSince1970: 1)
            && damaged.lastError == Date(timeIntervalSince1970: 9))
        #expect(damaged.said == "clean, without a journal, 87 errors counted")
        #expect(DiskHeader(superblock: Data(count: 1024)) == nil, "no ext4")
    }
}

// The guest's cached files given back: when the Mac has too many files
// open, no more often than it helps, and never holding anything up.

import Foundation
import Synchronization
import Testing
import VisorContainerCore

extension EngineTests {
    /// The Mac's open files: the guest's cached ones, which a drop closes,
    /// over what everything else holds.
    final class OpenFiles: Sendable {
        let cached: Mutex<Int>
        let others: Mutex<Int>
        let logged = Mutex<[String]>([])

        init(cached: Int, others: Int = 15000) {
            self.cached = Mutex(cached)
            self.others = Mutex(others)
        }

        /// The limits of a Mac as it comes.
        var now: HostOpenFiles {
            HostOpenFiles(open: cached.withLock { $0 } + others.withLock { $0 }, most: 491_520, mostPerProcess: 245_760)
        }

        func lines(_ part: String) -> Int { logged.withLock { $0.filter { $0.contains(part) }.count } }
    }

    private func started(_ rig: Rig, _ files: OpenFiles) async throws -> (ContainerEngine, FakeMachine) {
        let engine = rig.engine(openFiles: { files.now }, log: { line in files.logged.withLock { $0.append(line) } })
        await rig.machines.setOnDrop { files.cached.withLock { $0 = 0 } }
        #expect(await engine.start().state == .running)
        let machine = try #require(await rig.machines.last)
        return (engine, machine)
    }

    @Test func theGuestsCachedFilesAreDroppedOnceTheMacHasTooManyOpen() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let files = OpenFiles(cached: 100_000)
        let (engine, machine) = try await started(rig, files)
        #expect(files.now.enough == 122_880)
        await engine.giveBackOpenFiles()
        #expect(await machine.drops == 0, "115,000 open: left alone")

        files.cached.withLock { $0 = 150_000 }
        await engine.giveBackOpenFiles()
        #expect(await machine.drops == 1)
        #expect(files.lines("had 165000 files open, and has 15000") == 1)

        // Filled again at once: 15 seconds between the two.
        files.cached.withLock { $0 = 150_000 }
        rig.advance(minutes: 10.0 / 60)
        await engine.giveBackOpenFiles()
        #expect(await machine.drops == 1)
        rig.advance(minutes: 6.0 / 60)
        await engine.giveBackOpenFiles()
        #expect(await machine.drops == 2)
        _ = await engine.stop()
    }

    @Test func aDropThatFreesLittleIsTriedLessAndLessOftenAndSaidOnce() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        // Something else on the Mac holds them.
        let files = OpenFiles(cached: 1000, others: 200_000)
        let (engine, machine) = try await started(rig, files)
        var minutes: [Int] = []
        for minute in 0..<240 {
            let before = await machine.drops
            await engine.giveBackOpenFiles()
            if await machine.drops > before { minutes.append(minute) }
            rig.advance(minutes: 1)
        }
        #expect(minutes == [0, 2, 6, 14, 30, 62, 122, 182], "each wait twice the last, an hour at most")
        #expect(files.lines("freed little") == 1)

        // The guest fills its cache meanwhile: dropped without waiting the hour out.
        files.cached.withLock { $0 = 100_000 }
        await engine.giveBackOpenFiles()
        #expect(await machine.drops == minutes.count + 1)
        #expect(files.lines("had 300000 files open, and has 200000") == 1)
        _ = await engine.stop()
    }

    @Test func aDropThatFailsOrHangsHoldsNothingUp() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let files = OpenFiles(cached: 150_000)
        let (engine, machine) = try await started(rig, files)
        await machine.setDropFails(true)
        await engine.giveBackOpenFiles()
        #expect(files.lines("couldn't be dropped") == 1)

        await machine.setDropFails(false)
        await machine.setDropHangs(true)
        rig.advance(minutes: 5)
        let dropping = Task { await engine.giveBackOpenFiles() }
        while await machine.drops < 2 { try await Task.sleep(for: .milliseconds(5)) }
        // The container answers, the idle stop looks, and no second drop
        // starts, while the call hangs.
        await engine.tick()
        await engine.giveBackOpenFiles()
        #expect(await machine.drops == 2)
        #expect(await engine.status().state == .running)
        await dropping.value
        #expect(files.lines("no answer within") == 1)

        await machine.setDropHangs(false)
        rig.advance(minutes: 60)
        await engine.giveBackOpenFiles()
        #expect(await machine.drops == 3)
        #expect(files.lines("and has 15000") == 1)
        _ = await engine.stop()
    }

    /// Just after a start the count climbs fastest, the agents listing
    /// their folders all at once: the server's own looks catch it.
    @Test(.timeLimit(.minutes(1))) func theFirstLooksAfterAStartCatchTheClimb() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.placed.withLock { $0 = 1 }
        let files = OpenFiles(cached: 0)
        let engine = rig.engine(openFiles: {
            // 45,000 more at each look: 9,000 a second.
            files.cached.withLock { $0 += 45000 }
            return files.now
        }, log: { line in files.logged.withLock { $0.append(line) } })
        await rig.machines.setOnDrop { files.cached.withLock { $0 = 0 } }
        await engine.serverStarted(openFilesEvery: .milliseconds(20))
        while files.lines("files dropped") == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(files.lines("had 150000 files open") == 1, "the third look, at 15,000 and 3 times 45,000")
        _ = await engine.stop()
    }

    /// The climb seen as four agents started together: 185,000 files in 65
    /// seconds, over and over. One process never reaches its limit.
    @Test func aClimbThatGoesOnNeverReachesTheLimit() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let files = OpenFiles(cached: 0)
        let (engine, machine) = try await started(rig, files)
        var most = 0
        for _ in 0..<120 {
            files.cached.withLock { $0 += 185_000 * 5 / 65 }
            most = max(most, files.now.open)
            rig.advance(minutes: 5.0 / 60)
            await engine.giveBackOpenFiles()
        }
        #expect(await machine.drops > 5)
        #expect(most < 150_000, "of 245,760")
        _ = await engine.stop()
    }

    @Test func theLimitFollowsTheMacs() {
        #expect(HostOpenFiles(open: 1, most: 491_520, mostPerProcess: 245_760).enough == 122_880)
        #expect(HostOpenFiles(open: 1, most: 983_040, mostPerProcess: 245_760).enough == 122_880)
        #expect(HostOpenFiles(open: 1, most: 200_000, mostPerProcess: 200_000).enough == 50000)
        #expect(HostOpenFiles(open: 400_000, most: 491_520, mostPerProcess: 245_760).nearlyOut)
    }
}

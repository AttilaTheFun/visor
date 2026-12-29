// The look at a container's devices after its start: later and on its own,
// said in the log, nothing stopped for it.

import Foundation
import Synchronization
import Testing
import VisorContainerCore

extension EngineTests {
    private func said(_ log: Log, _ words: String) async -> Bool {
        for _ in 0..<500 {
            if log.lines.withLock({ $0.contains { $0.contains(words) } }) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func itsDevicesAreLookedAtAfterItsStart() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let log = Log()
        let engine = rig.engine(devicesPause: .milliseconds(300), log: { line in log.lines.withLock { $0.append(line) } })
        #expect(await engine.start().state == .running)
        let machine = try #require(await rig.machines.last)
        // Started, and not looked at yet.
        #expect(await !machine.execs.contains { $0.id.hasPrefix("devices-") })
        await machine.setDevices("21b6 1:3 /dev/null\n6180 fe:20 /dev/vdz\ndev-done\ndisk-done\n")
        #expect(await said(log, "devices in it that aren't covered: /dev/vdz"))
        #expect(await engine.status().state == .running)
        _ = await engine.stop()
    }

    @Test func aLookThatCantRunStopsNothing() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let log = Log()
        let engine = rig.engine(devicesPause: .milliseconds(1), log: { line in log.lines.withLock { $0.append(line) } })
        #expect(await engine.start().state == .running)
        #expect(await said(log, "its devices couldn't be looked at"))
        #expect(await engine.status().state == .running)
        _ = await engine.stop()
    }

    @Test func oneStoppedInTheMeantimeIsntLookedAt() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine(devicesPause: .milliseconds(100))
        #expect(await engine.start().state == .running)
        let machine = try #require(await rig.machines.last)
        _ = await engine.stop()
        try await Task.sleep(for: .milliseconds(400))
        #expect(await !machine.execs.contains { $0.id.hasPrefix("devices-") })
    }

    private final class Log: Sendable { let lines = Mutex<[String]>([]) }
}

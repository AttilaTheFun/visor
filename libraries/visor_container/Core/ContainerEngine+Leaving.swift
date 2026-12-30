// Ending the container so that its disk is whole (docs/containers.md, "Its
// disk, whole"): what the guest hasn't written is written, its processes
// end, what they left is written too, and only then is the disk unmounted
// and the VM ended. The unmount can fail; what was written before it stays.
//
// The VM ends with Visor's process, so an update, a relaunch or a quit goes
// by here first (leave): the disk was still mounted before, as at a power cut.

import Foundation

extension ContainerEngine {
    /// The longest a step may take. Together, `leaveLimit` at most, which is
    /// well within the 30 seconds launchd gives a process to end.
    struct EndLimits {
        var write: Duration
        /// Nil: as long as it takes.
        var stop: Duration?

        static let stopping = EndLimits(write: .seconds(20), stop: nil)
        static let leaving = EndLimits(write: .seconds(4), stop: .seconds(8))
    }

    static let leaveLimit: Duration = .seconds(20)

    /// Visor's process is about to end: stopped, not held (its sessions
    /// carry on at the next start), and started no more. Returns once it's
    /// stopped, or `within` has passed.
    public func leave(within limit: Duration = ContainerEngine.leaveLimit) async {
        leaving = true
        guard machine != nil || starting != nil || stopping != nil else { return }
        do {
            try await Self.within(limit) { await self.stop(reason: "Visor is ending", limits: .leaving) }
        } catch {
            context.log("container: warning: not stopped within \(limit), and Visor ends now: its disk may not be unmounted")
        }
    }

    /// `machine` ended, step by step: a step that fails is said, and the
    /// next is taken all the same.
    func end(_ machine: any ContainerMachine, _ limits: EndLimits) async {
        await step("its disk couldn't be written out", limits.write) { try await machine.writeOut() }
        await step("its processes couldn't be ended", limits.write) { try await machine.endProcesses() }
        let written = await step("its disk couldn't be written out after its processes ended", limits.write) { try await machine.writeOut() }
        let stopped = await step("its disk wasn't unmounted" + (written ? ", though all was written to it" : ""), limits.stop) { try await machine.stop() }
        guard stopped, let layout, let header = DiskHeader.read(layout.rootfs) else { return }
        context.log("container: \(header.clean && header.errors == 0 ? "" : "warning: ")its disk is \(header.said)")
    }

    @discardableResult
    private func step(_ failed: String, _ limit: Duration?, _ body: @escaping @Sendable () async throws -> Void) async -> Bool {
        do {
            if let limit { try await Self.within(limit, body) } else { try await body() }
            return true
        } catch {
            note("\(failed): \(Self.describe(error))")
            return false
        }
    }
}

// Ending the container so that its disk is whole (docs/containers.md, "Its
// disk, whole"): what the guest hasn't written is written, its processes
// end, what they left is written too, and only then is the disk unmounted
// and the VM ended. The unmount can fail; what was written before it stays.
//
// The VM ends with Visor's process, so an update, a relaunch or a quit goes
// by here first (leave): the disk was still mounted before, as at a power cut.

import Foundation

extension ContainerEngine {
    /// The longest each step of a stop may take.
    struct EndLimits {
        var write: Duration
        var processes: Duration
        /// Written out once more, after its processes ended.
        var writeAgain: Duration
        /// The unmount, which writes out what's left too, and the VM's end.
        var stop: Duration

        var all: Duration { write + processes + writeAgain + stop }

        /// While Visor runs on: nothing waits for it.
        static let stopping = EndLimits(write: .seconds(60), processes: .seconds(10), writeAgain: .seconds(30), stop: .seconds(120))
        /// An update, a relaunch or a quit: 150 seconds, less than the 240 an
        /// update's watch gives the app while it stops its containers
        /// (AppRelaunchWatch.stoppingWithin). A write-out given up on goes on
        /// in the guest, and the unmount, which waits for it, has the time.
        static let leaving = EndLimits(write: .seconds(20), processes: .seconds(4), writeAgain: .seconds(6), stop: .seconds(120))
        /// Asked by TERM, by launchd's `grace` in seconds between its TERM
        /// and its KILL (nil: not known): the longer limits only where it
        /// has the minute they need.
        static func onTerm(grace: Int?) -> EndLimits { (grace ?? 0) >= 60 ? .leavingInAMinute : .leavingSoon }
        /// 48 seconds, and 54 with the moment its VM has to be gone: less
        /// than the 60 launchd gives the app's job from 0.118 on, the most it
        /// gives any (ExitTimeOut).
        static let leavingInAMinute = EndLimits(write: .seconds(22), processes: .seconds(4), writeAgain: .seconds(6), stop: .seconds(16))
        /// 20 seconds, less than the 30 launchd gave the app's job before.
        static let leavingSoon = EndLimits(write: .seconds(8), processes: .seconds(2), writeAgain: .seconds(3), stop: .seconds(7))
    }

    /// Visor's process is about to end: stopped, not held (its sessions
    /// carry on at the next start), and started no more. Returns once it's
    /// stopped, or the time there is has passed; `soon`: a KILL follows. A
    /// stop under way is waited for in its own times: only the wait for its
    /// processes is shortened, never a write-out or the unmount.
    public func leave(soon: Bool) async {
        await leave(limits: soon ? .onTerm(grace: context.termGrace()) : .leaving)
    }

    func leave(limits: EndLimits) async {
        leaving = true
        hurriedProcesses = min(hurriedProcesses ?? limits.processes, limits.processes)
        if let endingProcesses {
            Task {
                try? await Task.sleep(for: limits.processes)
                endingProcesses.cancel()
            }
        }
        guard machine != nil || starting != nil || stopping != nil else { return }
        // Past its steps' limits, the moment its VM has to be gone: one that
        // stays is logged before Visor ends.
        let all = max(limits.all, stoppingLimits?.all ?? .zero)
        do {
            try await Self.within(all + context.goneWithin + .seconds(1)) { await self.stop(reason: "Visor is ending", limits: limits) }
        } catch {
            context.log("container: warning: not stopped within \(all), and Visor ends now: its disk may not be unmounted")
        }
    }

    /// `machine` ended, step by step: a step that fails is said, and the
    /// next is taken all the same.
    func end(_ machine: any ContainerMachine, _ limits: EndLimits) async {
        let log = context.log
        await step("its disk couldn't be written out", limits.write, done: "its disk written out") { try await machine.writeOut() }
        let ending = Task { _ = await step("its processes couldn't be ended", min(limits.processes, hurriedProcesses ?? limits.processes)) { try await machine.endProcesses() } }
        endingProcesses = ending
        await ending.value
        endingProcesses = nil
        let written = await step("its disk couldn't be written out after its processes ended", limits.writeAgain,
                                 done: "what its processes left written out") { try await machine.writeOut() }
        await step("its disk wasn't unmounted" + (written ? ", though all was written to it" : ""), limits.stop, done: "its disk unmounted") {
            try await Self.stopOrCutOff(machine, log: log)
        }
        guard await checkGone(machine) else {
            context.log("container: warning: how its disk was left isn't known: its VM is still there")
            return
        }
        guard let layout else { return }
        if let header = DiskHeader.read(layout.rootfs) {
            context.log("container: \(header.clean && header.errors == 0 ? "" : "warning: ")its disk is \(header.said)")
        } else {
            context.log("container: warning: how its disk was left isn't known: its header can't be read")
        }
        lookAtDisk(mounted: false)
    }

    /// Its own stop; where that fails and leaves its VM, which it does each
    /// time it's asked then, the VM is cut off. Not where it failed only
    /// for being given up on (within): it may be writing yet.
    static func stopOrCutOff(_ machine: any ContainerMachine, log: @Sendable (String) -> Void) async throws {
        do {
            try await machine.stop()
        } catch {
            if !Task.isCancelled, await !machine.isGone() {
                do {
                    try await machine.cutOff()
                    log("container: warning: its VM didn't stop by itself, and was cut off")
                } catch {
                    log("container: warning: its VM couldn't be cut off: \(describe(error))")
                }
            }
            throw error
        }
    }

    /// Whether `machine`'s VM has ended, asked for a few seconds: one that
    /// stays is kept in mind, and said.
    @discardableResult
    func checkGone(_ machine: any ContainerMachine) async -> Bool {
        let until = ContinuousClock.now + context.goneWithin
        while await !machine.isGone() {
            guard ContinuousClock.now < until else {
                stuck = machine
                note(ContainerEngineError.diskInUse.description)
                return false
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// Throws while the last VM hasn't let go of the disk: never two on one.
    func checkLetGo() async throws {
        guard let last = stuck else { return }
        guard await last.isGone() else { throw ContainerEngineError.diskInUse }
        stuck = nil
        context.log("container: its last VM is gone")
    }

    /// `body`, given up on after `limit`; `done`: how long it took is
    /// logged as it.
    @discardableResult
    private func step(_ failed: String, _ limit: Duration, done: String? = nil, _ body: @escaping @Sendable () async throws -> Void) async -> Bool {
        let began = ContinuousClock.now
        do {
            try await Self.within(limit, body)
            if let done {
                let took = (ContinuousClock.now - began).components
                let tenths = took.seconds * 10 + took.attoseconds / 100_000_000_000_000_000
                context.log("container: \(done) in \(tenths / 10).\(tenths % 10) s")
            }
            return true
        } catch {
            note("\(failed): \(error is CancellationError ? "given up on, as Visor is ending" : Self.describe(error))")
            return false
        }
    }
}

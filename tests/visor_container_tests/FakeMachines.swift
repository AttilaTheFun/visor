// A ContainerBackend with no VM: a boot is recorded and answers at once;
// `relay-client check` ends with the status given (a line written to its
// log), and the authorities' trust at once; any other process runs until
// it's signalled or the machine stops;
// the main process ends when it's stopped, or when a test says it crashed.

import Foundation
import VisorContainerCore

actor FakeMachines: ContainerBackend {
    var checkStatus: Int32 = 0
    var failBoot = false
    private var onDrop: @Sendable () -> Void = {}
    private(set) var boots: [FakeMachine] = []

    func setCheckStatus(_ status: Int32) {
        checkStatus = status
        for machine in boots { Task { await machine.setCheckStatus(status) } }
    }

    /// What dropping the guest's cached files does, in each machine booted after.
    func setOnDrop(_ body: @escaping @Sendable () -> Void) { onDrop = body }

    private var boxes = ""
    /// What each machine booted after lists as its boxes.
    func setBoxes(_ listing: String) { boxes = listing }

    /// A boot fails once its VM is made; whether that VM stays.
    private var failsHalfway: Bool?
    func setFailsHalfway(_ stays: Bool?) { failsHalfway = stays }

    func setFailBoot(_ fail: Bool) { failBoot = fail }

    /// A boot fails whenever the spec has read-only disks: for the retry that
    /// starts again without them. `disksVMStays` makes that VM stay (not go)
    /// after it's stopped, so the engine must not retry (never two on a disk).
    private var failsWithDisks = false
    private var disksVMStays = false
    /// The root filesystem as such a boot leaves it; nil: as it was.
    private var rootfsLeft: Data?
    func setRootfsLeft(_ data: Data?) { rootfsLeft = data }
    func setFailsWithDisks(_ fail: Bool, vmStays: Bool = false) { failsWithDisks = fail; disksVMStays = vmStays }

    func boot(_ spec: ContainerBootSpec) async throws -> any ContainerMachine {
        if failBoot { throw FakeBootError() }
        for other in boots where other.spec.rootfs == spec.rootfs {
            if await !other.stopped { bootsOnAMountedDisk += 1 }
        }
        let machine = FakeMachine(spec: spec, checkStatus: checkStatus, onDrop: onDrop)
        if failsWithDisks, !spec.disks.isEmpty {
            try rootfsLeft?.write(to: spec.rootfs)
            if disksVMStays { await machine.setStaysThere(true) }
            boots.append(machine)
            throw ContainerBootFailure(FakeBootError(), machine: machine)
        }
        await machine.setBoxes(boxes)
        boots.append(machine)
        if let failsHalfway {
            await machine.setStaysThere(failsHalfway)
            throw ContainerBootFailure(FakeBootError(), machine: machine)
        }
        return machine
    }

    var last: FakeMachine? { boots.last }
    /// Boots on a disk another still had mounted.
    private(set) var bootsOnAMountedDisk = 0
}

struct FakeBootError: Error, CustomStringConvertible {
    var description: String { "the fake VM wouldn't boot" }
}

actor FakeMachine: ContainerMachine {
    let spec: ContainerBootSpec
    var checkStatus: Int32
    private(set) var execs: [ContainerProcessSpec] = []
    private(set) var stopped = false
    /// What each program says when asked its version; any other can't be run.
    private var says = ["claude": "2.1.356 (Claude Code)", "codex": "codex-cli 0.180.0"]
    /// What the look at its devices lists; nil: it can't be run.
    private var devices: String?
    /// What box-start was run with, and answers.
    private(set) var beside: [(program: String, arguments: [String], rights: [String], id: String)] = []
    private var besideAnswers: (status: Int32, said: String) = (0, "box 4711\n")
    private(set) var kernel: [String: String] = [:]
    /// What the look at its boxes lists.
    private var boxes = ""
    private(set) var drops = 0
    private var dropFails = false
    private var dropHangs = false
    private let onDrop: @Sendable () -> Void
    private var processes: [FakeProcess] = []
    private var mainWaiters: [CheckedContinuation<Int32, Never>] = []
    private var mainStatus: Int32?

    init(spec: ContainerBootSpec, checkStatus: Int32, onDrop: @escaping @Sendable () -> Void) {
        self.onDrop = onDrop
        self.spec = spec
        self.checkStatus = checkStatus
    }

    func setCheckStatus(_ status: Int32) { checkStatus = status }

    func setDevices(_ listing: String?) { devices = listing }

    func setBeside(_ status: Int32, _ said: String) { besideAnswers = (status, said) }

    func setBoxes(_ listing: String) { boxes = listing }

    func runBeside(_ program: String, arguments: [String], rights: [String], id: String) async throws -> (status: Int32, said: String) {
        beside.append((program, arguments, rights, id))
        return besideAnswers
    }

    func setKernel(_ name: String, to value: String) async throws { kernel[name] = value }

    func setSays(_ program: String, _ words: String?) { says[program] = words }

    func exec(_ process: ContainerProcessSpec) async throws -> any ContainerMachineProcess {
        execs.append(process)
        if process.arguments == [ContainerEngine.relayClient, "check"] {
            let line = checkStatus == 0 ? "agent-proxy answers through the relay (/run/agent-proxy/relay.sock)\n"
                                        : "the relay (/run/agent-proxy/relay.sock) closed without an answer\n"
            try Self.append(line, to: process.log)
            return FakeProcess(ended: checkStatus)
        }
        // agent-proxy's authorities made the system's trust: done at once.
        if process.arguments.first == "/bin/sh", process.arguments.last?.contains("update-ca-certificates") == true {
            return FakeProcess(ended: 0)
        }
        if process.id.hasPrefix("boxes-") {
            if process.arguments.dropFirst(2).first?.contains("flock") == true { try Self.append(boxes, to: process.log) }
            return FakeProcess(ended: 0)
        }
        if process.id.hasPrefix("devices-") {
            if let devices { try Self.append(devices, to: process.log) }
            return FakeProcess(ended: devices == nil ? 127 : 0)
        }
        if process.arguments.prefix(2) == ["/opt/visor/bin/visor-agent-host", "bazel-setup"] { return FakeProcess(ended: 0) }
        if let ask = process.arguments.firstIndex(of: "sh"), process.arguments.dropFirst(2).first?.contains("--version") == true {
            guard let words = says[Self.program(process.arguments[ask + 1])] else { return FakeProcess(ended: 127) }
            try Self.append(words + "\n", to: process.log)
            return FakeProcess(ended: 0)
        }
        let made = FakeProcess(ended: nil)
        processes.append(made)
        return made
    }

    func setDropFails(_ fails: Bool) { dropFails = fails }
    func setDropHangs(_ hangs: Bool) { dropHangs = hangs }

    func dropFileCache() async throws {
        drops += 1
        if dropFails { throw FakeBootError() }
        // Never answers, cancelled or not.
        if dropHangs { await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in } }
        onDrop()
    }

    func waitMain() async -> Int32 {
        if let mainStatus { return mainStatus }
        return await withCheckedContinuation { mainWaiters.append($0) }
    }

    /// How it was ended, in order.
    private(set) var ending: [String] = []
    private var writeOutFails = false
    private var stopFails = false
    private var stopHangs = false
    /// How many of its write-outs never end, from the first.
    private var hangingWriteOuts = 0
    func setHangingWriteOuts(_ count: Int) { hangingWriteOuts = count }
    /// Its VM stays, whatever its stop did.
    private var staysThere = false
    func setStaysThere(_ stays: Bool) { staysThere = stays }
    /// How long after its stop it's gone.
    private var goneAfter: Duration?
    /// Its own stop leaves the VM; the system's ends it, or can't.
    private(set) var cutOffs = 0
    private var cutOffFails = false
    func setCutOffFails(_ fails: Bool) { cutOffFails = fails }
    func cutOff() async throws {
        cutOffs += 1
        if cutOffFails { throw FakeBootError() }
        staysThere = false
    }
    func setGoneAfter(_ time: Duration) { goneAfter = time }
    private var stoppedAt: ContinuousClock.Instant?
    func isGone() async -> Bool {
        guard stopped, !staysThere, let stoppedAt else { return false }
        return goneAfter.map { ContinuousClock.now >= stoppedAt + $0 } ?? true
    }
    func setWriteOutFails(_ fails: Bool) { writeOutFails = fails }
    func setStopFails(_ fails: Bool) { stopFails = fails }
    private var stopTakes: Duration?
    func setStopTakes(_ time: Duration) { stopTakes = time }
    func setStopHangs(_ hangs: Bool) { stopHangs = hangs }

    func writeOut() async throws {
        ending.append("written out")
        if writeOutFails { throw FakeBootError() }
        if hangingWriteOuts > 0 {
            hangingWriteOuts -= 1
            // Never answers, cancelled or not.
            await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
        }
    }

    /// Its processes' end never answers.
    private var processesHang = false
    func setProcessesHang(_ hangs: Bool) { processesHang = hangs }

    func endProcesses() async throws {
        ending.append("processes ended")
        if processesHang { await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in } }
        for process in processes { await process.end(137) }
    }

    func stop() async throws {
        ending.append("stopped")
        // Never answers, cancelled or not.
        if stopHangs { await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in } }
        if let stopTakes { try? await Task.sleep(for: stopTakes) }
        stopped = true
        stoppedAt = .now
        for process in processes { await process.end(137) }
        endMain(0)
        if stopFails { throw FakeBootError() }
    }

    /// Its main process dies under it.
    func crash(_ status: Int32) { endMain(status) }

    private func endMain(_ status: Int32) {
        guard mainStatus == nil else { return }
        mainStatus = status
        for waiter in mainWaiters { waiter.resume(returning: status) }
        mainWaiters = []
    }

    /// A version not chosen yet, by the program it holds.
    private static func program(_ path: String) -> String {
        path.contains("/.partial-") ? "new " + (path.split(separator: "/").last.map(String.init) ?? "") : path
    }

    var checks: Int { execs.filter { $0.arguments.last == "check" }.count }

    static func append(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        } else {
            try Data(text.utf8).write(to: url)
        }
    }
}

actor FakeProcess: ContainerMachineProcess {
    private var status: Int32?
    private var waiters: [CheckedContinuation<Int32, Never>] = []
    private(set) var signals: [Int32] = []

    init(ended: Int32?) { status = ended }

    func signal(_ number: Int32) async throws {
        signals.append(number)
        end(128 + number)
    }

    func wait() async throws -> Int32 {
        if let status { return status }
        return await withCheckedContinuation { waiters.append($0) }
    }

    func end(_ code: Int32) {
        guard status == nil else { return }
        status = code
        for waiter in waiters { waiter.resume(returning: code) }
        waiters = []
    }
}

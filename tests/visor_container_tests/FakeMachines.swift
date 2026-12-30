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

    func setFailBoot(_ fail: Bool) { failBoot = fail }

    func boot(_ spec: ContainerBootSpec) async throws -> any ContainerMachine {
        if failBoot { throw FakeBootError() }
        let machine = FakeMachine(spec: spec, checkStatus: checkStatus, onDrop: onDrop)
        await machine.setBoxes(boxes)
        boots.append(machine)
        return machine
    }

    var last: FakeMachine? { boots.last }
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

    func stop() async {
        stopped = true
        for process in processes { await process.end(137) }
        endMain(0)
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

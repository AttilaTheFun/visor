// A booted Sessions container (ContainerMachine): a LinuxContainer, and its
// main process's settings, which each process exec'd starts from (the
// image's environment, working folder and user).

import Containerization
import ContainerizationOCI
import ContainerizationOS
import Foundation
import Synchronization
import Virtualization
import VisorContainerCore

struct ContainerizationMachine: ContainerMachine {
    let container: LinuxContainer
    /// Its VM, asked how it stands once the container won't say.
    let vm: any VirtualMachineInstance
    let base: LinuxProcessConfiguration

    func exec(_ process: ContainerProcessSpec) async throws -> any ContainerMachineProcess {
        var config = base
        config.arguments = process.arguments
        config.environmentVariables = process.environment(over: base.environmentVariables)
        if let directory = process.workingDirectory { config.workingDirectory = directory }
        config.terminal = false
        // Its standard input: the bytes given, then closed (Containerization
        // closes the guest's end once the stream ends); else none.
        config.stdin = process.input.map(InputBytes.init)
        let log = try LogWriter(process.log)
        config.stdout = log
        config.stderr = log
        let started = try await container.exec(process.id, configuration: config)
        try await started.start()
        return ContainerizationProcess(process: started)
    }

    /// A process of the VM's own init's, outside every container
    /// (Containerization's, with no container named): its program is read
    /// from the folder shared into the VM, not through the container.
    func runBeside(_ program: String, arguments: [String], rights: [String], id: String) async throws -> (status: Int32, said: String) {
        let capabilities = try rights.map { try CapabilityName(rawValue: $0) }
        let container = container
        return try await container.withVirtualMachineInstance { vm in
            guard let share = vm.mounts[container.id]?.first(where: { $0.type == "virtiofs" && $0.destination == ContainerEngine.toolsInGuest }) else {
                throw ContainerEngineError.notRunning
            }
            var process = ContainerizationOCI.Process(args: ["/run/virtiofs/\(share.source)/\(program)"] + arguments, env: [])
            process.capabilities = Containerization.LinuxCapabilities(capabilities: capabilities).toOCI()
            process.noNewPrivileges = true
            let port = Self.nextPort.withLock { next in
                next += 1
                return next
            }
            let listener = try vm.listen(port)
            defer { try? listener.finish() }
            let agent = try await vm.dialAgent()
            do {
                // Both its outputs are one: it sees to that.
                try await agent.createProcess(id: id, containerID: nil, stdinPort: nil, stdoutPort: port, stderrPort: nil, ociRuntimePath: nil,
                                              configuration: ContainerizationOCI.Spec(process: process), options: nil)
                _ = try await agent.startProcess(id: id, containerID: nil)
                let status = try await agent.waitProcess(id: id, containerID: nil, timeoutInSeconds: 30)
                try? await agent.deleteProcess(id: id, containerID: nil)
                try? await agent.close()
                try? listener.finish()
                // It has ended, so what it said is here, or on its way.
                let connection = await listener.first { _ in true }
                defer { try? connection?.close() }
                return (status.exitCode, connection.map(Self.words) ?? "")
            } catch {
                try? await agent.signalProcess(id: id, containerID: nil, signal: 9)
                try? await agent.deleteProcess(id: id, containerID: nil)
                try? await agent.close()
                throw error
            }
        }
    }

    /// Above the framework's own ports, which count up from 0x1000_0000.
    private static let nextPort = Mutex<UInt32>(0x3000_0000)

    /// To its end: 16 KiB at most, and no more than a second for each part.
    /// Its other end is in the VM, so it's not trusted to end.
    private static func words(_ connection: FileHandle) -> String {
        var said: [UInt8] = []
        var part = [UInt8](repeating: 0, count: 4096)
        while said.count < 16 << 10 {
            var ready = pollfd(fd: connection.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&ready, 1, 1000) == 1 else { break }
            let count = read(connection.fileDescriptor, &part, part.count)
            guard count > 0 else { break }
            said += part[..<count]
        }
        return String(decoding: said, as: UTF8.self)
    }

    func setKernel(_ name: String, to value: String) async throws {
        try await container.withVirtualMachineInstance { vm in
            let agent = try await vm.dialAgent()
            do {
                guard let vminit = agent as? Vminitd else { throw ContainerEngineError.notRunning }
                try await vminit.sysctl(settings: [name: value])
            } catch {
                try? await agent.close()
                throw error
            }
            try await agent.close()
        }
    }

    func dropFileCache() async throws {
        try await container.withVirtualMachineInstance { vm in
            let agent = try await vm.dialAgent()
            do {
                // Through the VM's own init: /proc/sys is read-only in the
                // container, its agents' root included. 3: files' contents
                // too, as a file with cached contents is kept otherwise.
                guard let vminit = agent as? Vminitd else { throw ContainerEngineError.notRunning }
                try await vminit.sysctl(settings: ["vm.drop_caches": "3"])
            } catch {
                try? await agent.close()
                throw error
            }
            try await agent.close()
        }
    }

    func waitMain() async -> Int32 {
        (try? await container.wait())?.exitCode ?? -1
    }

    func writeOut() async throws {
        try await withAgent { try await $0.sync() }
    }

    func endProcesses() async throws {
        // As container.stop() does it: all but the VM's own init.
        try await withAgent { _ = try await $0.kill(pid: -1, signal: SIGKILL) }
    }

    func stop() async throws {
        do {
            try await container.stop()
        } catch {
            // It gives up on the VM where one of its own steps failed.
            if vm.state == .running { try? await vm.stop() }
            throw error
        }
    }

    /// Ended already, or starting or stopping by itself.
    private struct CannotStopNow: Error, CustomStringConvertible {
        let state: Int
        var description: String { "macOS can't stop it now (its state is \(state))" }
    }

    /// Virtualization's own stop. Containerization's throws before it gets
    /// there where closing its clock's connection fails, each time it's asked.
    func cutOff() async throws {
        guard let vm = vm as? VZVirtualMachineInstance else { return try await vm.stop() }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            vm.vmQueue.async {
                let machine = vm.vzVirtualMachine
                guard machine.canStop else { return done.resume(throwing: CannotStopNow(state: machine.state.rawValue)) }
                machine.stop { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                }
            }
        }
    }

    func isGone() async -> Bool {
        // Virtualization's own state: Containerization has one word,
        // `unknown`, for a VM that failed and for one that is pausing,
        // paused, resuming, saving or restoring, which still has its disk.
        guard let vm = vm as? VZVirtualMachineInstance else { return vm.state == .stopped }
        return vm.vmQueue.sync {
            switch vm.vzVirtualMachine.state {
            // `error`: it ended with one, and can't be used again.
            case .stopped, .error: true
            default: false
            }
        }
    }

    /// `body` with a connection of its own to the VM's init.
    private func withAgent(_ body: @escaping @Sendable (any VirtualMachineAgent) async throws -> Void) async throws {
        try await container.withVirtualMachineInstance { vm in
            let agent = try await vm.dialAgent()
            do {
                try await body(agent)
            } catch {
                try? await agent.close()
                throw error
            }
            try await agent.close()
        }
    }
}

/// A process's standard input that is some bytes and then its end
/// (Containerization's ReaderStream).
struct InputBytes: ReaderStream {
    let bytes: Data

    func stream() -> AsyncStream<Data> {
        AsyncStream { continuation in
            continuation.yield(bytes)
            continuation.finish()
        }
    }
}

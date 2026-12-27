// A booted Sessions container (ContainerMachine): a LinuxContainer, and its
// main process's settings, which each process exec'd starts from (the
// image's environment, working folder and user).

import Containerization
import Foundation
import VisorContainerCore

struct ContainerizationMachine: ContainerMachine {
    let container: LinuxContainer
    let base: LinuxProcessConfiguration

    func exec(_ process: ContainerProcessSpec) async throws -> any ContainerMachineProcess {
        var config = base
        config.arguments = process.arguments
        config.environmentVariables = Self.merged(base.environmentVariables, process.environment)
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

    func stop() async {
        try? await container.stop()
    }

    /// `NAME=VALUE`s with `extra` set over them.
    static func merged(_ list: [String], _ extra: [String: String]) -> [String] {
        guard !extra.isEmpty else { return list }
        let kept = list.filter { entry in !extra.keys.contains(String(entry.split(separator: "=", maxSplits: 1).first ?? "")) }
        return kept + extra.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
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

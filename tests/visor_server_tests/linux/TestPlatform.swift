import Foundation
import VisorServer
import VisorServerCLI
import VisorServerLinux
import VisorSystem

/// Linux's platform for the tests: secrets in memory, and what the server
/// keeps in a scratch folder.
enum TestPlatform {
    static func install() {
        var platform = LinuxSystem().platform(log: { _ in }, lifecycle: TestLifecycle())
        platform.secrets = MemorySecrets()
        platform.host = HostDetails(name: "Test Linux", dataDirectory: scratch)
        platform.tools = ToolsWithoutAgents(system: platform.tools)
        ServerPlatform.current = platform
    }

    private static let scratch: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("visor-tests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
}

/// This computer's tools without the agents installed on it: where the tests
/// run in an agent's container, a server under test would ask the real ones
/// for their models, and an answer that comes late is the next test's. One a
/// test puts on the PATH is still found.
private struct ToolsWithoutAgents: ToolLocating {
    let system: any ToolLocating

    private func holdsNoAgent(_ folder: String) -> Bool {
        folder.hasPrefix(FileManager.default.temporaryDirectory.path)
            || !["claude", "codex", "ori"].contains { FileManager.default.isExecutableFile(atPath: folder + "/" + $0) }
    }

    var directories: [String] { system.directories.filter(holdsNoAgent) }
    func searchPath(_ environment: [String: String]) -> [String] { system.searchPath(environment).filter(holdsNoAgent) }
    func fileNames(for tool: String) -> [String] { system.fileNames(for: tool) }
    func ask(for tool: String) async -> String? { nil }
    func environment(_ base: [String: String]) -> [String: String] { system.environment(base) }
    func searchPath(_ directory: String, before environment: [String: String]) -> [String: String] {
        system.searchPath(directory, before: environment)
    }
    func command(_ executable: String, _ arguments: [String]) -> ShellCommand { system.command(executable, arguments) }
    var certificateBundle: String? { system.certificateBundle }
}

/// A server under test is never relaunched or ended by the tests.
private struct TestLifecycle: ServerLifecycle {
    @MainActor func relaunch(installing build: String?, carrying sessions: String) -> String? { "not in tests" }
    @MainActor func terminate() {}
}

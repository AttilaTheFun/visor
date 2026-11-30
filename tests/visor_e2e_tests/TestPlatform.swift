import Foundation
import VisorServer
import VisorServerCLI
import VisorServerLinux
import VisorSystem

/// Linux's platform for the run, as the server's own tests install it:
/// secrets in memory, and what the server keeps in a scratch folder.
enum TestPlatform {
    static func install(dataDirectory: URL) {
        var platform = LinuxSystem().platform(log: { _ in }, lifecycle: TestLifecycle())
        platform.secrets = MemorySecrets()
        platform.host = HostDetails(name: "Visor e2e", dataDirectory: dataDirectory)
        ServerPlatform.current = platform
    }
}

/// The server under test is never relaunched or ended by it.
private struct TestLifecycle: ServerLifecycle {
    @MainActor func relaunch(installing build: String?, carrying sessions: String) -> String? { "not in tests" }
    @MainActor func terminate() {}
}

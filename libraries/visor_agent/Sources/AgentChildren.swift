import Foundation
import VisorSystem

/// What every session's agent is given wherever it runs, and where native
/// sessions' wrappers dial the driver: the memory guard's limit, and the
/// folder of the server's sockets.
@MainActor
package enum AgentChildren {
    /// The most memory a session's agent and what it runs may use, in
    /// bytes (0: no limit): its wrapper's memory guard holds it to this.
    package static var memoryLimit: UInt64 = defaultMemoryLimit

    /// Half the computer's memory: room for the rest of it, and for the
    /// other sessions, when one runs away.
    static var defaultMemoryLimit: UInt64 { ProcessInfo.processInfo.physicalMemory / 2 }

    /// The server's folder for its agents' files (`hosts`, its name from
    /// when agents ran under hosts of their own), and its sockets' unless
    /// VISOR_RUNTIME_DIR names another place for them.
    package static var folder: URL { HostFolders.dataFolder.appendingPathComponent("hosts", isDirectory: true) }

    /// Where the binary keeps the sockets instead: the app group's
    /// container's `r/` (VisorPlaces), where they have short names. Nil: as
    /// before.
    package static var placedSocketFolder: URL?

    /// Where the sockets are: VISOR_RUNTIME_DIR's `hosts`, else where the
    /// binary places them, else in `folder`.
    package static func socketFolder(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        HostFolders.runtimeDirectory(in: environment)?.appendingPathComponent("hosts", isDirectory: true) ?? placedSocketFolder ?? folder
    }

    /// The socket file native sessions' wrappers dial the driver at
    /// (VisorDriver.Listening's): no port, and only this user can reach it.
    package static func driverSocket(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        socketFolder(environment: environment).appendingPathComponent(shortSocketNames(environment: environment) ? "d.sock" : "driver.sock")
    }

    /// Whether the sockets have short names: in the folder placed.
    package static func shortSocketNames(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        HostFolders.runtimeDirectory(in: environment) == nil && placedSocketFolder != nil
    }
}

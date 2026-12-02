import Foundation
import VisorSystem

/// Where an agent is started: under a host of its own (HostedChild), so it
/// outlives the server — unless detaching is turned off
/// (VisorServer.detachesAgents), when it is on the server's own pipes
/// (PipedChild). Never the one in place of the other: an agent that is to
/// be detached and cannot be is not started, and says why.
@MainActor
package enum AgentChildren {
    /// Whether agents run under hosts, as the server was set (on unless
    /// turned off).
    package static var detach = true
    /// The most memory a session's agent and what it runs may use, in
    /// bytes (0: no limit): the host's memory guard holds it to this.
    package static var memoryLimit: UInt64 = defaultMemoryLimit

    /// Half the computer's memory: room for the rest of it, and for the
    /// other sessions, when one runs away.
    static var defaultMemoryLimit: UInt64 { ProcessInfo.processInfo.physicalMemory / 2 }

    /// Where the hosts' log is, and their sockets unless VISOR_RUNTIME_DIR
    /// names another place for them.
    static var folder: URL { HostFolders.dataFolder.appendingPathComponent("hosts", isDirectory: true) }

    /// Where the binary keeps the hosts' sockets instead: the app group's
    /// container's `r/` (VisorPlaces, 0.66 behind a setting), where they
    /// have short names (`h-<8 hex>.sock`). Nil: as before.
    package static var placedSocketFolder: URL?

    /// What starts the hosts: the server's own process (as it always was)
    /// unless the binary gives another.
    package static var spawner: any AgentHostSpawner = ProcessAgentHostSpawner()

    /// Where the hosts' sockets are: VISOR_RUNTIME_DIR's `hosts`, else
    /// where the binary places them, else beside their log.
    static func socketFolder(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        HostFolders.runtimeDirectory(in: environment)?.appendingPathComponent("hosts", isDirectory: true) ?? placedSocketFolder ?? folder
    }

    /// The socket file native sessions' wrappers dial the driver at
    /// (VisorDriver.Listening's), beside the hosts' sockets: no port, and
    /// only this user can reach it.
    package static func driverSocket(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        socketFolder(environment: environment).appendingPathComponent(shortSocketNames(environment: environment) ? "d.sock" : "driver.sock")
    }

    /// Whether the hosts' sockets have short names: in the folder placed.
    static func shortSocketNames(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        HostFolders.runtimeDirectory(in: environment) == nil && placedSocketFolder != nil
    }

    /// Why hosts cannot be started, as found the first time one was
    /// wanted (the program does not change while the server runs).
    private static var checked: (program: String, problem: String?)?

    /// What stops agents running under hosts here; nil when nothing does.
    package static func hostProblem() -> String? {
        guard let hosting = SystemPlatform.current.agentHosts else { return "this system has no agent host" }
        if let checked, checked.program == hosting.program { return checked.problem }
        let problem = hosting.problem()
        checked = (hosting.program, problem)
        return problem
    }

    /// What an agent that cannot be detached says.
    package static func undetachable(_ problem: String) -> String {
        "Visor could not start this agent apart from the server: \(problem). Turn off “Run agents apart from the server” in Visor "
            + "Server's settings, or set VISOR_DETACH_AGENT_HOST=0, to run agents as the server's own children."
    }

    /// `session` is the Visor session the agent is for: an agent with one is
    /// hosted, when agents are detached, its host started by `spawner`.
    /// `harness` is the agent's kind (`claude`, `codex`), for the spawner.
    static func start(executable: String, arguments: [String], directory: String, environment: [String: String],
                      session: String?, harness: String = "", spawner: (any AgentHostSpawner)? = nil) throws -> any AgentChild {
        let command = SystemPlatform.current.tools.command(executable, arguments)
        if detach, let session {
            if let problem = hostProblem() { throw AgentProcessError.spawnFailed(undetachable(problem)) }
            guard let hosting = SystemPlatform.current.agentHosts else { throw AgentProcessError.spawnFailed(undetachable("this system has no agent host")) }
            return try HostedChild.start(executable: command.executable, arguments: command.arguments, directory: directory,
                                         environment: environment, session: session, harness: harness, in: folder,
                                         socketsIn: socketFolder(), shortNames: shortSocketNames(), memoryLimit: memoryLimit,
                                         hosting: hosting, spawner: spawner ?? Self.spawner)
        }
        return try PipedChild(executable: command.executable, arguments: command.arguments, directory: directory, environment: environment)
    }
}

import Foundation

/// Where agents run apart from the server, so it can restart (or crash)
/// and they work on: each under a host of its own (visor-agent-host),
/// started by the server and listening on a socket file the server
/// connects to again after a restart. Nil in `SystemPlatform` (and
/// `ServerPlatform`) where the system has no host (a test's).
public protocol AgentHosting: Sendable {
    /// The host program.
    var program: String { get }
    /// Why the host cannot be started here (the program is not there, or
    /// does not run); nil when it can.
    func problem() -> String?
    /// A connection to the socket at `path`; nil when nothing listens
    /// there.
    @MainActor func connect(_ path: String) async -> (any ByteStream)?
    /// agent-wrapper's program (beside the host's unless a system says).
    var wrapperProgram: String { get }
    /// Starts a wrapper apart from the server (WrapperStart): its process id.
    @MainActor func startWrapper(_ start: WrapperStart) throws -> Int32
    /// A wrapper's status once it has ended; nil while it runs.
    func wrapperEnded(_ pid: Int32) -> Int32?
}

/// A wrapper's start (agent_protocol's agent-wrapper), for a native session
/// whose agent dials the server's driver (ServerSettings.nativeAgentsDialIn).
public struct WrapperStart: Sendable {
    public var program: String
    public var arguments: [String]
    public var environment: [String: String]
    /// Where it starts.
    public var directory: String
    /// What it reads on its standard input to its end (the agent's token,
    /// AGENT_TOKEN_FD 0): never in its environment or its arguments.
    public var input: String
    /// The file its output and errors are appended to.
    public var log: String

    public init(program: String, arguments: [String] = [], environment: [String: String], directory: String, input: String, log: String) {
        self.program = program
        self.arguments = arguments
        self.environment = environment
        self.directory = directory
        self.input = input
        self.log = log
    }
}

extension AgentHosting {
    /// agent-wrapper, beside the host program: in a Mac app's Helpers, or
    /// beside visor-server on Linux.
    public var wrapperProgram: String {
        ((program as NSString).deletingLastPathComponent as NSString).appendingPathComponent("agent-wrapper")
    }

    /// Starts a wrapper as the server's own child, which leads a session of
    /// its own (setsid, as visor-agent-host does), so it outlives the
    /// server and keeps what the system grants the server's children:
    /// its process id. Where the system has no way to, it says so.
    @MainActor public func startWrapper(_ start: WrapperStart) throws -> Int32 {
        throw WrapperStartRefusal()
    }

    /// Whether a wrapper started here has ended: its status once it has,
    /// nil while it runs.
    public func wrapperEnded(_ pid: Int32) -> Int32? { -1 }
}

/// A system with no way to start a wrapper apart from the server.
public struct WrapperStartRefusal: Error, CustomStringConvertible {
    public init() {}
    public var description: String { "this system can't start agent-wrapper apart from the server" }
}

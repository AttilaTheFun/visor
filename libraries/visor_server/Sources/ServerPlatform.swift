// What the server takes from the system it runs on, given once at launch
// by the binary that runs it: the menu bar app on a Mac, the command-line
// server on Linux. Everything else the server does is the same
// everywhere, and this library asks nothing of the system except through
// what is given here. The pieces the code below the server shares
// (VisorSystem) are its SystemPlatform, installed with it.

import ClaudeTranscript
import Foundation
import Synchronization
import VisorSystem

public struct ServerPlatform: Sendable {
    /// Listening on loopback, and the connections that arrive.
    public var listening: any Listening
    /// Signals to processes by id, and what a process is.
    public var processes: any ProcessSignals
    /// Where the password and the push key are kept.
    public var secrets: any SecretStore
    /// Requests to other computers' servers, and to APNs.
    public var fetching: any HTTPFetching
    /// A request that never reaches this computer itself, whatever its host's
    /// name leads to by then.
    public var fetchElsewhere: @Sendable (OutgoingRequest) async throws -> OutgoingRequest.Answer
    /// Signing pushes with the owner's APNs key; nil where pushes are not
    /// sent.
    public var pushSigning: (any PushSigning)?
    /// A picture's size, read from its header.
    public var images: any ImageMeasuring
    /// Word of a followed file being written.
    public var files: any FileWatching
    /// Where the agents' tools are.
    public var tools: any ToolLocating
    /// This computer: its name, and where the server keeps what it keeps.
    public var host: HostDetails
    /// Relaunching into another build, and quitting.
    public var lifecycle: any ServerLifecycle
    /// Hosts the agents run under, apart from the server; nil where they
    /// are the server's own children.
    public var agentHosts: (any AgentHosting)?
    /// Its logs, for `visor_logs`; nil where it keeps none in files.
    public var logs: ServerLogs?
    /// What the server says it is doing, a line at a time.
    public var log: @Sendable (String) -> Void

    public init(listening: any Listening, processes: any ProcessSignals,
                secrets: any SecretStore, fetching: any HTTPFetching,
                fetchElsewhere: @escaping @Sendable (OutgoingRequest) async throws -> OutgoingRequest.Answer = { _ in throw URLError(.cannotConnectToHost) },
                pushSigning: (any PushSigning)?,
                images: any ImageMeasuring, files: any FileWatching, tools: any ToolLocating, host: HostDetails,
                lifecycle: any ServerLifecycle, agentHosts: (any AgentHosting)? = nil,
                logs: ServerLogs? = nil, log: @escaping @Sendable (String) -> Void) {
        self.listening = listening
        self.processes = processes
        self.secrets = secrets
        self.fetching = fetching
        self.fetchElsewhere = fetchElsewhere
        self.pushSigning = pushSigning
        self.images = images
        self.files = files
        self.tools = tools
        self.host = host
        self.lifecycle = lifecycle
        self.agentHosts = agentHosts
        self.logs = logs
        self.log = log
    }

    /// The pieces of it the code below the server takes (VisorSystem).
    public var system: SystemPlatform {
        SystemPlatform(tools: tools, processes: processes, host: host, images: images, files: files, agentHosts: agentHosts,
                       log: log)
    }

    private static let given = Mutex<ServerPlatform?>(nil)

    /// The platform the binary gave. Asking before one was given is a
    /// mistake in the binary, and stops it. Giving one gives its pieces to
    /// SystemPlatform.current too, so the two never differ.
    public static var current: ServerPlatform {
        get {
            guard let platform = given.withLock({ $0 }) else { fatalError("The server was used before ServerPlatform.current was set") }
            return platform
        }
        set {
            // Under the server's lock, so two givings can't leave the two
            // platforms differing.
            given.withLock {
                $0 = newValue
                SystemPlatform.current = newValue.system
            }
        }
    }
}

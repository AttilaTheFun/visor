// The Sessions container's engine as the server reaches it
// (docs/containers.md): given by the binary that has one (Visor's
// background server on a Mac, `Visor --server`: its ContainerEngine on
// Apple's Containerization), none elsewhere. The server answers
// `GET /api/container` and `POST /api/container/start|stop|restart` with
// it, tells it of each change of the settings, gives agent-proxy a relay
// port when the container is turned on, and runs the agents of the
// sessions placed in it there (the container runner, VisorServer+ContainerRunner).

import VisorProtocol

public protocol SessionsContainer: AnyObject, Sendable {
    /// How it stands now.
    func status() async -> ContainerStatus
    /// Started (with no egress, its check run again); how it stands after.
    func start() async -> ContainerStatus
    /// Stopped, and held so (its sessions' agents wait for Start Agent);
    /// how it stands after.
    func stop() async -> ContainerStatus
    /// This server's process is about to end, and the container with it:
    /// stopped with its disk whole, not held (its sessions carry on at the
    /// next start), and not started again. `soon`: the process is killed in
    /// less than half a minute (launchd's TERM), so within 20 seconds; else
    /// within 45.
    func leave(soon: Bool) async
    /// Stopped and started again, taking a new image if one is pinned;
    /// how it stands after.
    func restart() async -> ContainerStatus
    /// A New Disk wanted (`true`) or called off (`false`); asking or calling
    /// off twice changes nothing. When wanted, at its next start the
    /// container gets a fresh, empty disk, and the disk there is set aside to
    /// recover from. How it stands after.
    func newDisk(wanted: Bool) async -> ContainerStatus
    /// The folders it shares, as its guest sees them: Sessions first, then
    /// the checkouts' folder if one is set. A session working under one
    /// keeps its folder when it moves in.
    var sharedFolders: [String] { get }
    /// The same folders, each with where it is on the host (the Visor
    /// volume's `Sessions/` for /Volumes/Sessions, once there's one volume).
    /// What the server reads and writes of them is at the host's path.
    var shares: [SharedFolder] { get }
    /// Host folders a read-only disk's file may not be in besides the shared
    /// ones (Visor's own containers folder). A requirement, not only the
    /// extension's default, so an engine's own answer is used through `any`.
    var reservedDiskFolders: [String] { get }
    /// A session's agent-wrapper started in it (started first if it isn't
    /// running); refused while it's off or has no egress.
    func startAgent(_ agent: ContainerAgent) async throws -> any ContainerAgentRun
    /// The server's settings, changed (or as they are when it's given).
    @MainActor func settingsChanged(_ settings: ServerSettings)
    /// Whether nothing listens on loopback's `port` now: what a relay port
    /// is chosen by.
    func loopbackPortIsFree(_ port: Int) -> Bool
    /// A command run to its end in it (started first if it isn't running),
    /// in place of one on this Mac: Super Compact's `claude -p` and the
    /// models' `initialize`, while the container is on. Refused while it's
    /// off or has no egress.
    func run(_ command: ContainerCommand) async throws -> ContainerCommandOutput
    /// Whether this computer keeps an OpenRouter key that agent-proxy puts
    /// on this container's requests: its agents can run by Ori then. Never
    /// the key.
    func hasOpenRouterKey() async -> Bool
    /// A box made for `session`, by the name its agent gives it: where its
    /// folder is, and its first process as the container numbers it.
    func makeBox(_ name: String, session: String) async throws -> (folder: String, process: Int)
    /// The boxes on its disk, while it runs, `measured` with what their
    /// files take; nil when it couldn't be told.
    func boxes(measured: Bool) async -> [ContainerBox]?
    /// `session`'s boxes ended, their folders kept; and deleted with them.
    func endBoxes(of session: String) async
    func deleteBoxes(of session: String) async
    /// The versions of the agents' programs it has, by the program's name,
    /// while it runs; none where it has its image's alone.
    func programs() async -> [String: AgentPrograms]
    /// The newest version of `program` published.
    func newestProgram(_ program: String) async throws -> String
    /// `version` of `program` fetched, checked, and tried in it: there to
    /// be chosen once this returns. Never by itself: a person asked.
    func fetchProgram(_ program: String, _ version: String) async throws
}

extension SessionsContainer {
    /// None, unless it says otherwise.
    public func makeBox(_ name: String, session: String) async throws -> (folder: String, process: Int) {
        throw AgentJobRefusal("This container makes no boxes.")
    }
    public func boxes(measured: Bool) async -> [ContainerBox]? { [] }
    public func endBoxes(of session: String) async {}
    public func deleteBoxes(of session: String) async {}
}

extension SessionsContainer {
    public func programs() async -> [String: AgentPrograms] { [:] }
    public func newestProgram(_ program: String) async throws -> String { throw AgentJobRefusal("This container's programs come with its image.") }
    public func fetchProgram(_ program: String, _ version: String) async throws {
        throw AgentJobRefusal("This container's programs come with its image.")
    }
}

extension SessionsContainer {
    /// One with nothing to put in order (a test's).
    public func leave(soon: Bool) async {}

    /// A container with no disk to replace (a test's): left as it is.
    public func newDisk(wanted: Bool) async -> ContainerStatus { await status() }
}

extension SessionsContainer {
    /// A container that runs no command (a test's): refused.
    public func run(_ command: ContainerCommand) async throws -> ContainerCommandOutput {
        throw AgentJobRefusal("This Sessions container runs no command.")
    }

    /// None, unless it says otherwise.
    public func hasOpenRouterKey() async -> Bool { false }
}

extension SessionsContainer {
    /// The same path on both, unless it says otherwise.
    public var shares: [SharedFolder] { sharedFolders.map { SharedFolder($0) } }

    /// Host folders a read-only disk's file may not be in besides the shared
    /// ones: Visor's own containers folder, where the root disks and templates
    /// it rewrites live. None, unless the engine says otherwise.
    public var reservedDiskFolders: [String] { [] }

    /// The Sessions folder, host and guest; nil when it shares none.
    public var sessionsShare: SharedFolder? { shares.first }

    /// The host's path of a path in its guest: itself when it's in no shared
    /// folder.
    public func onHost(_ path: String) -> String { shares.host(forGuest: path) ?? path }
}

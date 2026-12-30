// The Sessions container as `GET /api/container` (an admin's) answers, and
// `POST /api/container/start` and `/stop` after what they did
// (docs/containers.md): its state, its resources, the image it runs (or
// would), how its egress check went, and what went wrong lately. The
// container engine (libraries/visor_container) makes it; Settings shows it.

public struct ContainerStatus: Equatable, Sendable {
    public var state: ContainerState
    /// The setting (ContainerSettings.enabled).
    public var enabled: Bool
    /// Whether this server can run it: a Mac with macOS 26 or later, Apple
    /// silicon and virtualization, in Visor's background server.
    public var canRun: Bool
    /// Its CPUs and memory: the running container's, else what it would
    /// start with now.
    public var cpus: Int?
    public var memoryGiB: Int?
    /// Its disk's size. Nil from a server that doesn't say.
    public var diskGiB: Int?
    /// Whether programs made for Intel run in the one that runs (Rosetta);
    /// nil while none does, and from a server that doesn't say.
    public var rosetta: Bool?
    /// Minutes with nothing in it before it's stopped.
    public var idleMinutes: Int?
    /// The agent image's digest (`sha256:…`): the running container's, else
    /// the one pinned; nil when none is.
    public var image: String?
    /// When the state began, in seconds since 1970.
    public var since: Double?
    /// The processes run in it now (exec'd: the sessions' wrappers, later).
    public var processes: Int
    /// agent-proxy's relay port, its way out; nil when none is set.
    public var relayPort: Int?
    /// What the egress check (`relay-client check`) said last.
    public var egress: String?
    /// What takes its start longer, while it does: its image fetched or
    /// unpacked (minutes). Nil otherwise, and from a server that doesn't say.
    public var preparing: String?
    /// How its disk stands, as its last start and the looks since had it.
    /// Nil before its first start, and from a server that doesn't say.
    public var disk: ContainerDisk?
    /// Whether a New Disk is wanted: at its next start it gets a fresh,
    /// empty disk and the one there is set aside to recover from. A person
    /// asks for it, and can call it off, in Settings.
    public var newDiskWanted = false
    /// What went wrong lately, the latest last (at most a few).
    public var errors: [String]
    /// Why it's held stopped, when it was stopped on purpose (Stop, or
    /// turned off): its sessions' agents wait for Start Agent then, rather
    /// than starting it again. Nil while it runs, and after a stop it
    /// takes up again by itself (a crash, an idle stop, a restart).
    public var held: String?
    /// Whether the container is signed in to Claude by itself (its own
    /// sign-in, from `/login` in a session there): its credentials file on
    /// Sessions, and `claude auth status` in it. Nil while it isn't running,
    /// or from a server that doesn't say (before 0.91).
    public var claudeSignedIn: Bool?
    /// The agents a session started in it can run ("claude", "codex"). Nil
    /// from a server that doesn't say: Claude Code alone.
    public var agents: [String]?
    /// The other ways its agents can be started in it, by agent (a raw
    /// AgentKind): Ori's, where its image has Ori and Visor keeps an
    /// OpenRouter key. Nil from a server that doesn't say: none.
    public var routes: [String: [AgentRouteCatalog]]?
    /// The agents whose sessions can move in and back ("claude", and "codex"
    /// from 0.92). Nil from a server that doesn't say: Claude Code's alone.
    public var moves: [String]?
    /// Whether Codex is signed in there, as the last refresh found it
    /// (`/login` in a Codex session there). Nil before it's looked at, when
    /// that couldn't be told (`codexSignInProblem` says why), or from a
    /// server that doesn't say.
    public var codexSignedIn: Bool?
    /// Why the last refresh of Codex's sign-in failed, when it did.
    public var codexSignInProblem: String?
    /// Antigravity there: whether it's installed, and how it stands. Nil from
    /// a server that doesn't say, or whose container is off.
    public var antigravity: ContainerAntigravity?
    /// Its restart asked for once no session in it works, or why the last
    /// one didn't come to it. Nil: none, or a server that knows of none.
    public var idleRestart: ContainerIdleRestart?
    /// The read-only disks a person added, as the last start had them (where
    /// each is mounted, and whether it's there). Empty from a server that
    /// doesn't say, and when none is added.
    public var readOnlyDisks: [ContainerReadOnlyDiskStatus] = []
    /// The reading of a read-only disk's file going on now (adding one, or
    /// Check Again), with how far it's got; nil when none is. At most one at a
    /// time.
    public var readOnlyDiskWork: ContainerReadOnlyDiskWork?

    public init(state: ContainerState, enabled: Bool = false, canRun: Bool = false, cpus: Int? = nil, memoryGiB: Int? = nil,
                idleMinutes: Int? = nil, image: String? = nil, since: Double? = nil, processes: Int = 0, relayPort: Int? = nil,
                egress: String? = nil, errors: [String] = [], held: String? = nil, claudeSignedIn: Bool? = nil) {
        self.state = state
        self.enabled = enabled
        self.canRun = canRun
        self.cpus = cpus
        self.memoryGiB = memoryGiB
        self.idleMinutes = idleMinutes
        self.image = image
        self.since = since
        self.processes = processes
        self.relayPort = relayPort
        self.egress = egress
        self.errors = errors
        self.held = held
        self.claudeSignedIn = claudeSignedIn
    }

    /// Whether a session may be started in it now, or would start it: on
    /// and runnable, and not refused for its egress.
    public var takesSessions: Bool { enabled && canRun && state != .off && state != .noEgress }

    /// Whether a session started in it can run `agent` (a raw AgentKind).
    public func runs(_ agent: String) -> Bool { (agents ?? ["claude"]).contains(agent) }

    /// Whether a session of `agent` (a raw AgentKind), started by `route`
    /// where there's one, can move in and back.
    public func canMove(_ agent: String, by route: AgentRoute? = nil) -> Bool {
        (moves ?? ["claude"]).contains(agent) && (route == nil || self.route(route, of: agent) != nil)
    }

    /// What it has for `agent` (a raw AgentKind) by `route`; nil where it
    /// can't be started so.
    public func route(_ route: AgentRoute?, of agent: String) -> AgentRouteCatalog? {
        routes?[agent]?.first { $0.route == route }
    }

    /// What a session started in it can be started with.
    public var choices: [AgentChoice] {
        AgentKind.allCases.filter { runs($0.rawValue) }.flatMap { agent in
            [AgentChoice(agent)] + (routes?[agent.rawValue] ?? []).filter { AgentRoute.known.contains($0.route) }.map { AgentChoice(agent, by: $0.route) }
        }
    }
}

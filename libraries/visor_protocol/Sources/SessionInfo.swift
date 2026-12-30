/// One session, as the sidebar lists it.
public struct SessionInfo: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var agent: AgentKind
    /// How its agent is started, when not as itself (OpenRouter's Ori).
    public var route: AgentRoute?
    /// The working directory the agent runs in.
    public var cwd: String
    /// The session's name: the client's, or the directory's name.
    public var title: String
    /// The agent is working on a turn.
    public var busy: Bool
    /// The agent is blocked on a permission the user has to grant.
    public var pendingApproval: ApprovalRequest?
    /// The process is gone (stopped by the user or exited); the transcript remains.
    public var ended: Bool
    /// Auto: the agent runs without permission prompts. Manual: Claude's
    /// acceptEdits / Codex's workspace-write sandbox. Switchable mid-session.
    public var skipPermissions: Bool
    /// Put away: the process was exited gracefully; the transcript and the
    /// agent's own session id are kept, so it resumes with the same
    /// parameters on unarchive (or on the next message).
    public var archived: Bool
    /// How to resume the agent's own session in a terminal, once known
    /// ("cd … && claude --resume <id>").
    public var resumeCommand: String?
    /// The model the user chose (nil: the provider's default). This alone
    /// drives what the agent is launched with, and only the user changes
    /// it — a turn that fell back to another model never overwrites it.
    public var model: String?
    /// The model a turn actually ran on, as the agent reported it: for
    /// display, so a fallback is visible; never for launching.
    public var reportedModel: String?
    /// True from the choice of another model until the agent says it has
    /// it, or a turn begun since has ended: `reportedModel` is still the
    /// one before, and no fallback. Nil otherwise, and from a server
    /// before 0.107.
    public var modelAsked: Bool?
    /// Why the agent didn't take the chosen model, in its own words: it
    /// runs on as it was. Nil once it does, or another is chosen.
    public var modelRefused: String?
    /// The agent-wrapper running its agent, by its version, as its hello
    /// said (agent_protocol 0.15.0's WrapperHello.version): a session under
    /// the wrapper's; nil for the host path's, or a wrapper too old to say.
    public var wrapperVersion: String?
    /// The effort level (nil: the model's default).
    public var effort: String?
    /// Tokens the agent's last request carried (its context), and the
    /// model's window. Both nil until a turn reports them.
    public var contextUsed: Int?
    public var contextLimit: Int?
    /// The agent compacted its context without saying its size after (one
    /// that says sets `contextUsed`), and no request since has said its
    /// size (`contextUsed` is nil until one does): the tokens it held
    /// before, 0 when the agent didn't say. Nil otherwise, and always from
    /// a server that doesn't tell of compactions.
    public var contextCompacted: Int?
    /// What the session has used in all, as far as Visor has seen it: nil
    /// until a turn reports it.
    public var usage: SessionUsage?
    /// What the user has said while the agent was working, in the order it
    /// was said. A turn in flight is not interrupted for it: the queue is
    /// handed over when the agent next falls idle.
    public var queued: [String] = []
    /// What the user said that the agent has been handed and has not yet
    /// written to its log, while it works (Codex compacting its context
    /// before it writes the message, for minutes): a client shows each as
    /// the user's row until the transcript carries it.
    public var delivered: [String] = []
    /// Seconds since 1970.
    public var created: Double
    /// The start of the latest message, for a list of sessions to show
    /// under each; nil before anything is said.
    public var preview: String?
    /// When the latest message arrived, seconds since 1970; nil before
    /// anything is said (the list falls back to `created`).
    public var updated: Double?
    /// The goal the agent is working toward (`/goal`), until it is met or
    /// cleared.
    public var goal: String?
    /// A loop the agent set itself (`/loop`): the next time it wakes,
    /// seconds since 1970, or the cron schedule it repeats on.
    public var loopWake: Double?
    public var loopCron: String?
    /// What the agent has running in the background and is waiting on
    /// between turns — a monitor, a command, a subagent — as the agent
    /// reports the list; empty when nothing is.
    public var background: [StatusItem] = []
    /// Where its turn stands (sending, thinking, responding, waiting on
    /// something), for the list's line under a session at work; nil when
    /// idle, and from a server of 0.64.1 or before (a client reads it from
    /// `busy`, `pendingApproval` and `background` then). Never read back
    /// from the store: a turn doesn't outlive the server that saw it.
    public var turn: TurnState?
    /// How much memory the agent and what it runs are using, in bytes, as
    /// its host last said; nil where the agent has no host, or is not
    /// running.
    public var memory: Int64?
    /// The conversation was carried on elsewhere, on a branch beside the
    /// one shown (another Claude Code resumed it): that branch's latest
    /// prompt, while the user has not chosen between them. The session
    /// keeps to its own branch unless told to continue that one.
    public var otherBranch: String?
    /// Where its agent is: nil from a server of 0.34 or before, whose
    /// agents are only ever restarted.
    public var agentState: AgentState?
    /// The container its agent ran in, from a server of 0.49 or before,
    /// when it ran in one rather than on the computer itself; nil on the
    /// computer, and always from a server of 0.50 or later.
    public var container: SessionContainer?
    /// The system its agent runs on: "macos" or "linux"; nil
    /// from a server of 0.37 or before.
    public var system: String?
    /// Its agent runs in a container that the server didn't make for it:
    /// the server's own, which every session there shares (a co-tenant
    /// container); nil from a server on a computer of its own.
    public var inContainer: Bool?
    /// The session it came from, when it is a fork or a branch of one: a
    /// client lists it under that session, not as one of its own.
    public var parent: String?
    /// How it came from `parent`.
    public var origin: SessionOrigin?
    /// Its side questions (`/btw`), while the person keeps them.
    public var side: [SideQuestion] = []
    /// The subagents its agent sent off, running or finished, until the
    /// person closes each.
    public var subagents: [SubagentInfo] = []
    /// The MCP servers its computer passes on to agents, and whether this
    /// session has each (on unless switched off; `mcp`).
    public var mcp: [MCPSwitch] = []
    /// How many messages from other sessions wait unread in its inbox, and
    /// when either of its boxes last changed (seconds since 1970): what
    /// tells an inspector showing them to read them again (`mail`).
    public var unreadMail: Int = 0
    public var mailChanged: Double?
    /// Whether the session tells the person anything — pushes from its
    /// server, a client's own notifications: on unless switched off
    /// (`notifications`), for a noisy session. Its state, preview and the
    /// widget's silent pushes go on regardless. The session's, kept on its
    /// server, so every device sees the same.
    public var notifications: Bool = true
    /// The kinds switched off while `notifications` is on (`PushKind`'s raw
    /// values): kept on its server like `notifications`. Nil from a server
    /// before 0.82, which has no such switches.
    public var notificationsOff: [String]?
    /// What its agent last asked to tell the person (the MCP tool
    /// `notify`), told by its server's push or by a client's own
    /// notification when its id is new.
    public var notification: SessionNotification?
    /// Where its latest turn came from (the one running, or the last):
    /// nil before its first, and from a server before 0.61, which a client
    /// takes as the person's own.
    public var turnOrigin: TurnOrigin?
    /// Super Compact's cut-over (docs/super-compact.md): the session that
    /// carries this one's work on, from its HANDOFF.md, once this one is
    /// archived for it (its mail goes there from then on); and, on that
    /// session, the one it carries on. Nil from a server before 0.64.
    public var continuedAs: String?
    public var continuedFrom: String?
    /// Where its agent runs on its server: this computer, its Sessions
    /// container, or a runner's. Nil from a server before 0.64, which a
    /// client takes as the computer's own (or `inContainer`'s).
    public var placement: SessionPlacement?
    /// True when its placement is the computer's admin container rather
    /// than its Sessions container (placement `container` either way, so
    /// a client before 0.79 sees it in a container); nil otherwise.
    public var adminContainer: Bool?
    /// Its placement in the admin container while it's there
    /// (AdminPlacement: moved in by whom, since and until when); nil
    /// otherwise.
    public var adminPlacement: AdminPlacement?
    /// What the files of the boxes its agent made take, in bytes, as last
    /// measured (docs/containers.md, "Boxes"): deleted with it. Nil: none.
    public var boxBytes: Double?
    /// True when its native agent commits and pushes as this computer's own
    /// user (its git config, and gh for its credentials) rather than as the
    /// bot the computer's agents file names (`agents/<kind>.env`): none of
    /// that file's git settings reach it. Nil otherwise, and from a server
    /// before 0.90. A container's agents commit as the gate's bot whatever
    /// it says.
    public var actsAsOwner: Bool?
    /// Pinned to the top of its computer's list: pinned sessions list
    /// first. The session's, kept by its server (in its row of the
    /// sessions' store), so every device lists the same. False from a
    /// server before 0.73, which has no pins.
    public var pinned: Bool {
        get { pin == true }
        set { pin = newValue ? true : nil }
    }
    /// What runs in it, by name: "Claude Code", "Ori Claude".
    public var agentTitle: String { route?.title(of: agent) ?? agent.title }
    /// `pinned` as it is kept: nil unless pinned, so the store, whose copy
    /// is never pinned (its pin is its row's), writes nothing of it.
    private var pin: Bool?

    public init(id: String, agent: AgentKind, cwd: String, title: String, busy: Bool = false, ended: Bool = false,
                skipPermissions: Bool = true, archived: Bool = false, resumeCommand: String? = nil,
                model: String? = nil, effort: String? = nil, created: Double) {
        self.id = id
        self.agent = agent
        self.cwd = cwd
        self.title = title
        self.busy = busy
        self.pendingApproval = nil
        self.ended = ended
        self.skipPermissions = skipPermissions
        self.archived = archived
        self.resumeCommand = resumeCommand
        self.model = model
        self.effort = effort
        self.created = created
    }

    // Decoded field by field, every one of them optional but `id`. The
    // store on disk was written by an older build, and a synthesised
    // decoder throws on a key that build had never heard of: adding one
    // non-optional property (`queued`) made every stored session
    // unreadable at a stroke, and the file was then written back empty.
    // A missing key is a default from here on.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        agent = try c.decodeIfPresent(AgentKind.self, forKey: .agent) ?? .claude
        route = try c.decodeIfPresent(AgentRoute.self, forKey: .route)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? "~"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        busy = try c.decodeIfPresent(Bool.self, forKey: .busy) ?? false
        pendingApproval = try c.decodeIfPresent(ApprovalRequest.self, forKey: .pendingApproval)
        ended = try c.decodeIfPresent(Bool.self, forKey: .ended) ?? false
        skipPermissions = try c.decodeIfPresent(Bool.self, forKey: .skipPermissions) ?? true
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        resumeCommand = try c.decodeIfPresent(String.self, forKey: .resumeCommand)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        reportedModel = try c.decodeIfPresent(String.self, forKey: .reportedModel)
        modelAsked = try c.decodeIfPresent(Bool.self, forKey: .modelAsked)
        modelRefused = try c.decodeIfPresent(String.self, forKey: .modelRefused)
        wrapperVersion = try c.decodeIfPresent(String.self, forKey: .wrapperVersion)
        effort = try c.decodeIfPresent(String.self, forKey: .effort)
        contextUsed = try c.decodeIfPresent(Int.self, forKey: .contextUsed)
        contextLimit = try c.decodeIfPresent(Int.self, forKey: .contextLimit)
        contextCompacted = try c.decodeIfPresent(Int.self, forKey: .contextCompacted)
        usage = try c.decodeIfPresent(SessionUsage.self, forKey: .usage)
        queued = try c.decodeIfPresent([String].self, forKey: .queued) ?? []
        delivered = try c.decodeIfPresent([String].self, forKey: .delivered) ?? []
        created = try c.decodeIfPresent(Double.self, forKey: .created) ?? 0
        preview = try c.decodeIfPresent(String.self, forKey: .preview)
        updated = try c.decodeIfPresent(Double.self, forKey: .updated)
        goal = try c.decodeIfPresent(String.self, forKey: .goal)
        loopWake = try c.decodeIfPresent(Double.self, forKey: .loopWake)
        loopCron = try c.decodeIfPresent(String.self, forKey: .loopCron)
        background = try c.decodeIfPresent([StatusItem].self, forKey: .background) ?? []
        memory = try c.decodeIfPresent(Int64.self, forKey: .memory)
        otherBranch = try c.decodeIfPresent(String.self, forKey: .otherBranch)
        // A state a later build wrote, which this one has not heard of, is none.
        agentState = (try? c.decodeIfPresent(AgentState.self, forKey: .agentState)) ?? nil
        container = try c.decodeIfPresent(SessionContainer.self, forKey: .container)
        system = try c.decodeIfPresent(String.self, forKey: .system)
        inContainer = try c.decodeIfPresent(Bool.self, forKey: .inContainer)
        parent = try c.decodeIfPresent(String.self, forKey: .parent)
        origin = (try? c.decodeIfPresent(SessionOrigin.self, forKey: .origin)) ?? nil
        side = try c.decodeIfPresent([SideQuestion].self, forKey: .side) ?? []
        subagents = try c.decodeIfPresent([SubagentInfo].self, forKey: .subagents) ?? []
        mcp = try c.decodeIfPresent([MCPSwitch].self, forKey: .mcp) ?? []
        unreadMail = try c.decodeIfPresent(Int.self, forKey: .unreadMail) ?? 0
        mailChanged = try c.decodeIfPresent(Double.self, forKey: .mailChanged)
        notifications = try c.decodeIfPresent(Bool.self, forKey: .notifications) ?? true
        notificationsOff = try c.decodeIfPresent([String].self, forKey: .notificationsOff)
        notification = try? c.decodeIfPresent(SessionNotification.self, forKey: .notification)
        turnOrigin = (try? c.decodeIfPresent(TurnOrigin.self, forKey: .turnOrigin)) ?? nil
        continuedAs = try c.decodeIfPresent(String.self, forKey: .continuedAs)
        continuedFrom = try c.decodeIfPresent(String.self, forKey: .continuedFrom)
        // A placement a later build wrote, which this one has not heard of, is none.
        placement = (try? c.decodeIfPresent(SessionPlacement.self, forKey: .placement)) ?? nil
        adminContainer = try c.decodeIfPresent(Bool.self, forKey: .adminContainer)
        adminPlacement = (try? c.decodeIfPresent(AdminPlacement.self, forKey: .adminPlacement)) ?? nil
        boxBytes = try c.decodeIfPresent(Double.self, forKey: .boxBytes)
        actsAsOwner = try c.decodeIfPresent(Bool.self, forKey: .actsAsOwner) == true ? true : nil
    }
}

import ClaudeTranscript
import MessageCache
import Foundation
import VisorAgent
import VisorProtocol

/// What the menu bar app keeps of a session on disk — every session, live
/// or archived, so a relaunch of the app loses nothing: each comes back
/// idle and resumes its agent's own session on the next message.
struct StoredSession: Codable {
    var info: SessionInfo
    var entries: [TranscriptEntry]
    var resumeID: String?
    /// The transcript's shape; older files (nil) grouped a turn's tool calls
    /// after its text and are rebuilt from the agent's own store on load.
    var shape: Int?
    /// The session was mid-turn when the app went away.
    var interrupted: Bool?
    /// The pid of an agent an earlier build ran on the old host path, so
    /// the update can end it (VisorServer+HostPathUpdate); nil once it has.
    var agentPID: Int32?
    /// The prompts the chat had shown, by the agent's own uuids: how a
    /// later reading of the session file tells a fork from progress.
    var shownPrompts: [String]?
    /// A notice the user has not yet acknowledged.
    var notice: String?
    /// The files beside each queued message (`info.queued`).
    var queuedImages: [[String]]?
    /// Where each queued message came from (`info.queued`): nil in a file
    /// from before it was kept, when each is told by its words.
    var queuedOrigins: [TurnOrigin]?
    /// The agent's running total as it last reported it.
    var reportedUsage: SessionUsage?
    /// Set when an earlier build left the agent running under its host
    /// (visor-agent-host, the old host path), until the update has ended it.
    var host: HostPathAgent?
    /// Where the conversation stood in the agent's file (SessionRecord).
    var head: String?
    var leaf: String?
    var otherBranch: String?
    var branchKept: Bool?
    /// A fork or branch not yet copied by its agent.
    var fork: PendingFork?
    /// The subagents seen running, and those the person closed.
    var watchedSubagents: [String]?
    var closedSubagents: [String]?
    /// The MCP servers it switched from their default (on or off).
    var mcpSwitched: [String: Bool]?
    /// Its inbox and outbox.
    var mailbox: Mailbox?
    /// An agent run under agent_protocol's wrapper, elsewhere, with this
    /// server as its driver: its process is the wrapper's stream, never a
    /// harness started here.
    var driven: Bool?
    /// A driven session's move: the agent that carries it on, its
    /// conversation and folder here (SessionRecord.move).
    var move: AgentJobMove?
    /// A container session whose agent ended because its container stopped
    /// or couldn't take it (SessionRecord.heldByContainer): started again
    /// with the container. Nil for any other.
    var heldByContainer: Bool?
    /// The container (a PlacedContainer) whose suspect disk its agent was told of.
    var toldOfDisk: String?
    /// Whether the conversation has rows before the first of `entries`, and
    /// the row that one follows, where it's known: what a client that has
    /// those joins these onto. Nil in a file from before 0.108.1.
    var moreBefore: Bool?
    var follows: String?
    /// Its pending wake-ups (wake_me): kept across a restart.
    var wakeUps: [WakeUp]?
    static let currentShape = 2

    init(info: SessionInfo, entries: [TranscriptEntry], resumeID: String?, shape: Int?,
         interrupted: Bool? = nil, agentPID: Int32? = nil, shownPrompts: [String]? = nil, notice: String? = nil,
         queuedImages: [[String]]? = nil, queuedOrigins: [TurnOrigin]? = nil, reportedUsage: SessionUsage? = nil, host: HostPathAgent? = nil,
         head: String? = nil, leaf: String? = nil, otherBranch: String? = nil, branchKept: Bool? = nil,
         fork: PendingFork? = nil, watchedSubagents: [String]? = nil, closedSubagents: [String]? = nil, mcpSwitched: [String: Bool]? = nil,
         mailbox: Mailbox? = nil, driven: Bool? = nil, move: AgentJobMove? = nil, heldByContainer: Bool? = nil, toldOfDisk: String? = nil,
         moreBefore: Bool? = nil, follows: String? = nil, wakeUps: [WakeUp]? = nil) {
        self.info = info
        self.entries = entries
        self.resumeID = resumeID
        self.shape = shape
        self.interrupted = interrupted
        self.agentPID = agentPID
        self.shownPrompts = shownPrompts
        self.notice = notice
        self.queuedImages = queuedImages
        self.queuedOrigins = queuedOrigins
        self.reportedUsage = reportedUsage
        self.host = host
        self.head = head
        self.leaf = leaf
        self.otherBranch = otherBranch
        self.branchKept = branchKept
        self.fork = fork
        self.watchedSubagents = watchedSubagents
        self.closedSubagents = closedSubagents
        self.mcpSwitched = mcpSwitched
        self.mailbox = mailbox
        self.driven = driven
        self.move = move
        self.heldByContainer = heldByContainer
        self.toldOfDisk = toldOfDisk
        self.moreBefore = moreBefore
        self.follows = follows
        self.wakeUps = wakeUps
    }

    /// Every field but the session itself is optional, so a file written
    /// by a build with fewer of them still reads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        info = try c.decode(SessionInfo.self, forKey: .info)
        entries = try c.decodeIfPresent([TranscriptEntry].self, forKey: .entries) ?? []
        resumeID = try c.decodeIfPresent(String.self, forKey: .resumeID)
        shape = try c.decodeIfPresent(Int.self, forKey: .shape)
        interrupted = try c.decodeIfPresent(Bool.self, forKey: .interrupted)
        agentPID = try c.decodeIfPresent(Int32.self, forKey: .agentPID)
        shownPrompts = try c.decodeIfPresent([String].self, forKey: .shownPrompts)
        notice = try c.decodeIfPresent(String.self, forKey: .notice)
        queuedImages = try c.decodeIfPresent([[String]].self, forKey: .queuedImages)
        queuedOrigins = (try? c.decodeIfPresent([TurnOrigin].self, forKey: .queuedOrigins)) ?? nil
        reportedUsage = try c.decodeIfPresent(SessionUsage.self, forKey: .reportedUsage)
        host = try c.decodeIfPresent(HostPathAgent.self, forKey: .host)
        head = try c.decodeIfPresent(String.self, forKey: .head)
        leaf = try c.decodeIfPresent(String.self, forKey: .leaf)
        otherBranch = try c.decodeIfPresent(String.self, forKey: .otherBranch)
        branchKept = try c.decodeIfPresent(Bool.self, forKey: .branchKept)
        fork = try c.decodeIfPresent(PendingFork.self, forKey: .fork)
        watchedSubagents = try c.decodeIfPresent([String].self, forKey: .watchedSubagents)
        closedSubagents = try c.decodeIfPresent([String].self, forKey: .closedSubagents)
        mcpSwitched = try c.decodeIfPresent([String: Bool].self, forKey: .mcpSwitched)
        mailbox = try c.decodeIfPresent(Mailbox.self, forKey: .mailbox)
        // Read back too: without it, every session moved to a runner came
        // back from a restart as this computer's, and the next message
        // started a native agent in its runner's folder (visor#424).
        driven = try c.decodeIfPresent(Bool.self, forKey: .driven)
        move = try c.decodeIfPresent(AgentJobMove.self, forKey: .move)
        heldByContainer = try c.decodeIfPresent(Bool.self, forKey: .heldByContainer)
        toldOfDisk = try c.decodeIfPresent(String.self, forKey: .toldOfDisk)
        moreBefore = try c.decodeIfPresent(Bool.self, forKey: .moreBefore)
        follows = try c.decodeIfPresent(String.self, forKey: .follows)
        wakeUps = try? c.decodeIfPresent([WakeUp].self, forKey: .wakeUps)
    }
}

/// An agent an earlier build left running under its host (visor-agent-host),
/// as its session was written down: where the host listened, and what it
/// was at. Only read, until the update has ended the agent (nothing
/// connects to a host any more), and written back as it was until then.
struct HostPathAgent: Codable, Equatable {
    var socket: String?
    var line: UInt64?
    var carried: [String: String]?
    var ownToken: Bool?
    var jwt: Bool?
}

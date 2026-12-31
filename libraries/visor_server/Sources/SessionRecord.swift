// One agent session as the server holds it: its process, its transcript as
// the agent's own log has it, where its turn stands and what waits, and who
// watches. The server applies an agent's events to a record and tells its
// subscribers what the record then says.

import ClaudeTranscript
import Foundation
import MessageCache
import VisorAgent
import VisorProtocol

/// One agent session on the host: its process, its transcript, who watches it.
@MainActor
public final class SessionRecord {
    public internal(set) var info: SessionInfo
    /// What the session is called: its title, or its agent's name.
    var displayName: String { info.title.isEmpty ? info.agentTitle : info.title }

    public internal(set) var entries: [TranscriptEntry] = [] {
        didSet {
            // Rows let go of because they are many: the conversation is
            // as it was (`letGoOfOldRows`).
            guard !lettingGo else { return }
            revision += 1
            stamp(from: oldValue)
            noteMarks(lookingBack: false)
            onRevision?()
        }
    }

    /// Counts up with every change to the rows; what a client syncing
    /// over HTTP compares to.
    public internal(set) var revision = 0
    /// The ephemeral state's revision: counts up with every change told
    /// to subscribers, for a client that polls for it instead.
    var stateRevision = 1

    /// Counts up when a client holding an older revision can no longer be
    /// brought up to date by a delta (the record of removed rows was let
    /// go): it takes the rows as a whole.
    /// Starts somewhere new with each run of the server, so a client that
    /// synced with an earlier run takes the rows as a whole.
    public internal(set) var generation = Int.random(in: 1...Int(Int32.max))

    /// The revision at which each row last changed or moved, so a client is
    /// given only the rows past the revision it holds.
    var rowSeq: [String: Int] = [:]

    /// Rows that went, and the revision they went at.
    var removedAt: [String: Int] = [:]

    /// How many removals are remembered before the record starts again.
    static let rememberedRemovals = 2000

    /// The latest revision a row let go of (`letGoOfOldRows`) was stamped
    /// at: a client holding an older one may lack that row, which the rows
    /// held can't give it, and takes the latest as a whole.
    var letGoThrough = 0
    /// Set while rows go because they are many, not because they went from
    /// the conversation.
    var lettingGo = false

    /// The turn's status lines so far — tool calls, subagents, shells,
    /// thinking — as announced, kept here so a client that subscribes
    /// mid-turn gets all of them. Cleared when the turn ends.
    var turn = TurnStatus()

    /// The slash commands the agent listed when it last ran here.
    var commands: [SlashCommand] = []

    var turnStatus: [StatusItem] { turn.items }

    /// The rows changed: whoever is waiting on a revision is answered.
    var onRevision: (() -> Void)?
    /// The person's message has been handed to the agent, which hasn't
    /// said anything since (its turn beginning, thinking, a tool): the
    /// turn is `sending` (TurnState).
    var sending = false
    /// The agent's words are the last thing it did: the turn is
    /// `responding`. Until a block of the message after them begins, or
    /// the turn ends.
    var responding = false
    /// Since when the agent has been compacting its context (seconds since
    /// 1970): the turn says so (TurnState.compacting). Until it says it no
    /// longer is, or the turn ends.
    var compacting: Double?
    /// Since when the agent has written nothing (seconds since 1970), once
    /// that is long (TurnState.quiet). Until it writes, or the turn ends.
    var quiet: Double?
    /// The turn's state as subscribers and the list were last told it
    /// (VisorServer+Turn); `info.turn` carries it to the list.
    var toldTurn = TurnState.idle
    /// Its turn states as they are told, a tool call's held for a beat
    /// (TurnPacer), and what tells those that wait once it is over.
    var turnPacer = TurnPacer()
    var turnPacing: Task<Void, Never>?

    public internal(set) var activity: String?
    public internal(set) var error: String?
    /// Not a `let`: a session whose folder moved is given a new agent,
    /// because the directory is fixed when the process spawns.
    package var process: AgentProcess

    /// The agent's events being handed to the server, one at a time and in
    /// the order the agent gave them.
    var listening: Task<Void, Never>?
    var isBound: Bool { listening != nil }

    /// Where the conversation stands in the agent's file: the prompt its
    /// latest turn began with (the branch a reading keeps to), and its
    /// newest message.
    var head: String?
    var leaf: String?
    /// The file's newest message is on another branch — something else
    /// carried the session on from beside it: that branch's latest prompt
    /// ("" when it has none). The agent is then resumed at `leaf`, rather
    /// than where Claude would, unless the user continues that branch.
    var otherBranch: String?
    /// The user chose to keep this branch over `otherBranch`: it is not
    /// offered again until the other branch goes on further.
    var branchKept = false
    /// A fork or branch whose agent has not made its copy yet: every agent
    /// made for it makes it, until one has.
    private(set) var pendingFork: PendingFork?
    /// Subagents seen running while this server watched: listed, finished
    /// or not, until the person closes each. Ones from before (a long
    /// session's history) are not.
    var watchedSubagents: Set<String> = []
    /// The agent's calls that sent a subagent off while this server
    /// watched: one that finished before it was first read is seen all the
    /// same.
    var subagentCalls: Set<String> = []
    var closedSubagents: Set<String> = []
    /// The MCP servers it switched from their default: on or off.
    var mcpSwitched: [String: Bool] = [:]
    /// What other sessions sent it and what it sent them
    /// (docs/agent-mail.md), kept with it. Its unread count and when it
    /// changed go out with the session's info, for clients to read it again.
    /// Run under agent_protocol's wrapper, with this server as its driver
    /// (VisorDriver): its rows come over the wrapper's stream.
    package var driven = false {
        didSet { placed() }
    }
    /// A driven session's move to a runner: the agent that carries it on
    /// there, its conversation and folder here, where it works there. Kept
    /// with the session (the sessions' store) while it is driven; only moveBack
    /// clears it.
    package var move: AgentJobMove? {
        didSet { placed() }
    }
    /// Whether a driven session's agent runs in a container (its job asks
    /// for one, or a container runner took it: VisorDriver's
    /// JobQueue.runsInContainer), as its driver says when its wrapper
    /// connects; until then, taken to. Such a session gets Visor's own MCP
    /// tools alone, never the servers this computer passes on
    /// (answerProxied). One on Visor's own native runner gets them.
    package var runsInContainer = true

    var mailbox = Mailbox() {
        didSet {
            guard mailbox != oldValue else { return }
            info.unreadMail = mailbox.unread
            info.mailChanged = Date().timeIntervalSince1970
            onInfoChanged?()
        }
    }
    /// Whether its agent has read_inbox, so a message to it goes to its
    /// inbox: one this launch starts does; one an earlier launch left
    /// running under its host may not, until it asks something with the
    /// new MCP server (VisorServer+AgentAsks.swift) or is made again.
    var takesMail = true
    /// Whether `info.background` is what runs in the agent's background
    /// now. Claude Code says its list whenever it changes, and a process of
    /// its starts with nothing there and says nothing until that changes,
    /// so the list is known from the start; not for an agent a launch
    /// picked up past what its host still kept of what it said.
    var backgroundKnown = true
    /// When the last of what its agent waited on in the background ended;
    /// nil once a turn has begun since. Its agent hears of it by a turn that
    /// begins a moment later.
    var backgroundEndedAt: ContinuousClock.Instant?
    /// When the agent's subagents were last read: at most every two
    /// seconds while they work.
    var subagentsRead: ContinuousClock.Instant?
    /// Being read again on the newest branch, at the user's word: the next
    /// reading starts the clients over, and is no fork to tell of.
    var switchingBranch = false
    var wentOnElsewhere: Bool { otherBranch != nil }

    /// The agent an earlier build left running on the old host path (its
    /// pid, and whether it ran under a host), until this launch has ended
    /// it and moved the session onto agent-wrapper (VisorServer+HostPathUpdate):
    /// written down until then, so a launch that goes before it's done
    /// does it again.
    var hostPathAgent: (pid: Int32?, host: HostPathAgent?)?

    /// The agent that ran before this one has been told to go and is not
    /// yet gone: what is said waits, so that two agents never hold the
    /// session at once.
    var held = false

    /// What is said waits rather than goes to the agent: the agent before
    /// this one is still going, or this one is not running (stopped, or
    /// on its way to or from it).
    var waits: Bool { held || info.agentState != .running }

    var subscribers: Set<ObjectIdentifier> = []

    /// The permission mode changed mid-turn: restart the process when the turn ends.
    var restartWhenIdle = false
    /// When a message or command last went over to its agent (deliver):
    /// one newer than its wrapper's last idle report may not have begun
    /// its turn yet (VisorServer+WrapperUpdate).
    var handedOver: ContinuousClock.Instant?

    /// The Claude or Codex account its agent started on, in a container signed in by
    /// itself; `VisorServer.noAccountOfItsOwn` where the container wasn't;
    /// nil for any other agent. With when it was last started again for
    /// another account, and the one its session was told of
    /// (VisorServer+ContainerAccountChange).
    var startedOnAccount: String?
    /// The MCP entries its container's agent was told of as it started; nil
    /// for any other agent (VisorServer+EntryRestarts).
    var startedWithEntries: Set<String>?
    /// What it was sent waits for its container to be signed in to Claude
    /// (VisorServer.waitsForSignIn).
    var heldForSignIn = false
    /// What it was sent waits for its container's restart
    /// (VisorServer.waitsForRestart).
    var heldForRestart = false
    var accountMoved: Date?
    /// When its driven agent was last started or started again, by whatever
    /// asked for it (startNextDriven).
    var agentStarted: Date?
    var toldOfAccount: String?
    /// The container whose disk may be damaged, once its agent was told so. Kept.
    var toldOfDisk: PlacedContainer?

    /// The ids of the clients' sends taken lately, with when: a send asked
    /// again (its answer lost on the way back) is taken once
    /// (`takeSend`).
    var takenSends: [String: Date] = [:]

    /// A turn was handed to the agent and never finished. Set when the
    /// message is sent, cleared when the agent goes idle, and persisted:
    /// after a kill it is the only sign that a reply is owed.
    var interrupted = false
    /// What its agent had running in the background when the server last
    /// stopped (shells, monitors, subagents: their labels), which went with
    /// that agent: the session is told so when its agent starts again, as
    /// one cut off mid-turn is (owedNudge). Never kept: read from the
    /// stored session's list once, at load.
    var lostBackground: [String] = []
    /// Its agent in a container ended because the container stopped (Stop,
    /// turned off, a Mac's quit before a move) or couldn't take it: unlike a
    /// person's Stop Agent, it's started again when the container next takes
    /// sessions, and at the server's next start. Kept; cleared when its agent
    /// starts again, or is stopped.
    var heldByContainer = false
    /// Why its last agent ended at work, by itself (AgentEnd), and how many
    /// in a row have, none finishing a turn. Of this launch alone.
    var cutOffWhy: String?
    var cutOffs = 0
    /// Its pending wake-ups (wake_me; VisorServer+WakeUps).
    var wakeUps: [WakeUp] = []
    /// What the session is owed when its agent starts again after a
    /// restart: the turn it was cut off in, the background it lost, or both;
    /// nil when neither.
    var owedNudge: String? {
        if interrupted { return VisorServer.cutNudge(VisorServer.resumeNudge, losing: lostBackground) }
        if !lostBackground.isEmpty { return VisorServer.backgroundNudge(lostBackground) }
        return nil
    }
    /// The nudge given: nothing owed any more.
    func nudged() {
        interrupted = false
        lostBackground = []
    }

    /// Of a background list, what the agent ran and waits on, by label:
    /// its shells, monitors and subagents while running. Its task list and
    /// a turn's own lines are not processes.
    static func backgroundProcesses(_ items: [StatusItem]) -> [String] {
        items.filter { $0.running && [.shell, .monitor, .subagent].contains($0.kind) }.map(\.label)
    }

    /// The agent's own session file, followed as it grows: the transcript
    /// of record for a Claude session. Rows announced by the process are
    /// only the ones the file does not carry.
    /// The file into the cache and to here, off the main thread.
    var indexer: SessionIndexer?
    /// Finding the file, then hearing what the indexer says of it; the
    /// conversation it is the file of.
    var following: Task<Void, Never>?
    var followed: String?
    /// A driven session's conversation file, for paging back (the server
    /// says where: VisorServer.pagingLog), and the one indexed now.
    var pagingLog: (() -> (url: URL, format: AgentLog.Format)?)?
    var pagedFile: URL?
    /// Whether the cache holds rows before the first one here, and the row
    /// the first one here follows ("" for none; nil when not known).
    var moreBefore = false
    var firstFollows: String?
    /// A sign-in of Claude Code's under way (`/login`), until it ends.
    var signIn: (any AgentSignIn)?

    /// How many times the file has been read in: what a test waits on.
    var fileLoads = 0

    /// The lines of the file the conversation holds, by uuid: what a new
    /// line must follow to be part of it rather than of a branch beside it.
    /// The prompts shown, in order, on the branch the chat follows. When
    /// the file is read again and the last of them is on an abandoned
    /// branch, the session was forked elsewhere and the chat moved to
    /// the newer branch — which the user is told, since nothing else
    /// would say why messages went away.
    var shownPrompts: [String] = []

    /// What the user is told about the session until they acknowledge it.
    var notice: String?
    /// The agent said its last goal was met (Codex, which says so rather
    /// than writing a row for it).
    var goalMet = false
    /// The agent says its goal itself (Codex): what it says, not the
    /// transcript's marks, is the session's goal.
    var goalReported = false
    /// The agent's running total as it last reported it: what the next
    /// report is measured from (`info.usage` is what was added up).
    var reportedUsage: SessionUsage?
    /// Rows the file produced, told to subscribers by the server.
    var onFileRows: (([TranscriptEntry]) -> Void)?
    /// The transcript was read again from the file and is different, or

    /// there is something new to tell: subscribers get the whole of it.
    var onFileReplaced: (() -> Void)?
    /// The session's summary changed (a new latest message): the list of

    /// sessions is sent again.
    var onInfoChanged: (() -> Void)?

    init(info: SessionInfo, process: AgentProcess, entries: [TranscriptEntry] = [], shownPrompts: [String] = [], notice: String? = nil) {
        self.info = info
        // A session made here, or from a server that keeps no state:
        // running unless put away.
        if info.agentState == nil { self.info.agentState = info.archived ? .stopped : .running }
        // Nothing is on its way to an agent this launch has not handed it.
        self.info.delivered = []
        // Nor is a turn going that this launch hasn't seen.
        self.info.turn = nil
        self.info.system = Self.system(of: info)
        self.info.inContainer = Self.inContainer(info)
        self.info.placement = .host
        // Its notifications' kinds, each switched on unless switched off:
        // listed, so clients know this server has the switches.
        if self.info.notificationsOff == nil { self.info.notificationsOff = [] }
        self.process = process
        self.entries = entries
        self.shownPrompts = shownPrompts
        self.notice = notice
    }

    /// How many prompts are remembered as shown: enough to count what a
    /// fork left behind.
    static let rememberedPrompts = 200

    /// Words sent to an agent that writes its own log, which the log has
    /// not written yet: kept here, not as rows — the transcript is the log.
    var unwritten: [UnwrittenTurn] = []
    /// How many turns have ended, for `letGoOfTaken` to know its idleness was unbroken.
    var turnsEnded = 0
    /// The last turns handed over, as the agent got them (`forAgent`) and as
    /// they were said: what it never began is put back so (`putBack`).
    var handedTurns: [(forAgent: String, text: String, images: [String], origin: TurnOrigin)] = []

    /// The on-disk copy of this session.
    var stored: StoredSession {
        // Never its pin: that is the database's (VisorServer+SessionPins).
        var kept = self.info
        kept.pinned = false
        // The outbox is written down with the session: what waits to be
        // sent, and the files it carries, survive a restart of the app.
        let last = keptRows
        return StoredSession(info: kept, entries: last.rows, resumeID: process.resumeID, shape: StoredSession.currentShape, interrupted: interrupted, agentPID: hostPathAgent?.pid, shownPrompts: Array(shownPrompts.suffix(Self.rememberedPrompts)), notice: notice, queuedImages: queuedImages, queuedOrigins: queuedOrigins, reportedUsage: reportedUsage, host: hostPathAgent?.host, head: head, leaf: leaf,
                             otherBranch: otherBranch, branchKept: branchKept ? true : nil, fork: pendingFork,
                             watchedSubagents: watchedSubagents.isEmpty ? nil : watchedSubagents.sorted(),
                             closedSubagents: closedSubagents.isEmpty ? nil : closedSubagents.sorted(),
                             mcpSwitched: mcpSwitched.isEmpty ? nil : mcpSwitched,
                             mailbox: mailbox.isEmpty ? nil : mailbox, driven: driven ? true : nil,
                             move: driven ? move : nil, heldByContainer: heldByContainer ? true : nil, toldOfDisk: toldOfDisk?.rawValue,
                             moreBefore: last.more, follows: last.follows,
                             wakeUps: wakeUps.isEmpty ? nil : wakeUps)
    }

    /// The session's resume command, refreshed from the process (the id is
    /// known only once a turn has started); a native session under
    /// agent-wrapper's, from the conversation its wrapper said.
    func refreshResume() {
        let command = process.resumeCommand ?? dialInResumeCommand
        // By its route: `ori claude -- --resume …`.
        info.resumeCommand = info.route.flatMap { route in
            command?.replacingOccurrences(of: "&& \(info.agent.tool) ", with: "&& \(route.rawValue) \(info.agent.tool) -- ")
        } ?? command
    }

    /// A native session under agent-wrapper (a dial-in's): the command that
    /// carries its conversation on in a terminal (as IdleProcess says it):
    /// the conversation its wrapper last said, else the one it began with. None before there is one, and
    /// none for a session in the Sessions container or on a runner, whose
    /// conversation is in that place's own folder, not this computer's.
    var dialInResumeCommand: String? {
        guard driven, let move, move.runsOn == NativeWrappers.runsOn else { return nil }
        let id = move.conversation.isEmpty ? move.resume : move.conversation
        guard !id.isEmpty else { return nil }
        let folder = info.cwd.contains(" ") ? "'\(info.cwd)'" : info.cwd
        switch info.agent {
        case .claude: return "cd \(folder) && claude --resume \(id)"
        case .codex: return "cd \(folder) && codex resume \(id)"
        case .antigravity, .unavailable: return nil
        }
    }

    func setArchived(_ archived: Bool) {
        info.archived = archived
        // Put away, its wake-ups go with it.
        if archived { wakeUps = [] }
        // Put away, its agent is ended; taken out, it runs with the next
        // message.
        info.agentState = archived ? .stopped : .running
        info.busy = false
        activity = nil
        sending = false
        responding = false
    }

    func markEnded() {
        info.ended = true
        info.busy = false
        stopFollowing()
        stopListening()
    }

    /// The outbox: what the user said during a turn, waiting for it to
    /// end — the words in `info.queued` (which clients see), and beside
    /// each the files it came with (already on this Mac, uploaded before
    /// the message was sent). Written down with the session.
    var queuedImages: [[String]] = []
    /// Where each queued message came from (the person, mail, the server's
    /// own nudge), lined up with `info.queued`: the turn it starts takes
    /// it (`info.turnOrigin`). Written down with the session.
    var queuedOrigins: [TurnOrigin] = []

    /// The folder the session runs in, after the project moved.
    func setCWD(_ cwd: String) { info.cwd = cwd }

    /// Makes this session a copy of `fork.from` once its agent starts:
    /// whether its agent can make one.
    func startFork(_ fork: PendingFork) -> Bool {
        guard process.fork(at: fork.at) else { return false }
        pendingFork = fork
        return true
    }

    /// The copy began, under `id`: the session is a conversation of its own.
    func forkMade(as id: String) {
        guard let pendingFork, id != pendingFork.from else { return }
        self.pendingFork = nil
    }

    /// In a container this server didn't make for it: the server's own.
    static func inContainer(_ info: SessionInfo) -> Bool? {
        ServerPlatform.current.host.inContainer ? true : nil
    }

    /// Where a session's agent runs: this computer, unless driven; then the
    /// Sessions container (Visor's own), or a dispatcher's runner.
    /// Its info's placement, and whether that's the admin container, as
    /// its driving and move say.
    private func placed() {
        info.placement = Self.placement(driven: driven, move: move)
        info.adminContainer = driven && move?.runsOn == PlacedContainer.admin.rawValue ? true : nil
    }

    static func placement(driven: Bool, move: AgentJobMove?) -> SessionPlacement {
        guard driven else { return .host }
        // A native session whose agent dials in is this computer's still.
        if move?.runsOn == NativeWrappers.runsOn { return .host }
        return move.flatMap { PlacedContainer(rawValue: $0.runsOn) } != nil ? .container : .runner
    }

    static func system(of info: SessionInfo) -> String? {
        let system = ServerPlatform.current.host.system
        return system.isEmpty ? nil : system
    }

    /// Swaps in an agent built for the new folder; the transcript stays.
    func replaceProcess(_ replacement: AgentProcess) {
        stopListening()
        process = replacement
        // Nothing has gone over to the new one yet.
        handedOver = nil
        // A new agent, with the MCP server this launch gives it.
        takesMail = true
        if let pendingFork { _ = replacement.fork(at: pendingFork.at) }
        // A new process starts with nothing in the background.
        backgroundEnded()
    }

    /// What its agent runs in the background now and waits on, by label.
    var agentBackground: [String] {
        let said = (process as? HandingBackProcess)?.backgroundSaid ?? []
        return Self.backgroundProcesses(said.isEmpty ? info.background : said)
    }

    /// The agent's process went, and what ran in its background with it:
    /// the next starts with nothing there.
    func backgroundEnded() {
        info.background = []
        backgroundKnown = true
        backgroundEndedAt = nil
    }

    /// Hands each of the agent's events to `handle`, in order, from now
    /// until the agent is replaced.
    func listen(_ handle: @escaping (AgentEvent) -> Void) {
        let events = process.events
        listening?.cancel()
        listening = Task {
            for await event in events {
                // Picked up as the agent was replaced: not the next one's.
                guard !Task.isCancelled else { return }
                handle(event)
            }
        }
    }

    /// What the agent says from here on is not heard.
    func stopListening() {
        listening?.cancel()
        listening = nil
    }

    func setPermissions(skip: Bool) { info.skipPermissions = skip; process.skipPermissions = skip }

    func setPendingApproval(_ request: ApprovalRequest?) { info.pendingApproval = request }

    func setTitle(_ title: String) { info.title = title }

    /// A turn has begun since the model was last chosen: its end settles
    /// what the agent made of the choice (SessionInfo.modelAsked).
    private var turnSinceModelAsked = false

    /// Another model was asked for, or the same one again.
    func askModel() {
        info.modelAsked = true
        info.modelRefused = nil
        turnSinceModelAsked = false
    }

    /// The agent says it has the chosen model.
    func modelTaken() {
        info.modelAsked = nil
        info.modelRefused = nil
    }

    func noteModelTurn(began: Bool) {
        if began {
            turnSinceModelAsked = true
        } else if turnSinceModelAsked {
            info.modelAsked = nil
        }
    }

    func setSettings(model: String?, effort: String?) {
        if model != info.model { askModel() }
        info.model = model
        info.effort = effort
        process.model = model
        process.effort = effort
    }

    /// How much of a transcript a client is sent first (its latest rows),
    /// and is kept here and in the store; the session file holds the rest,
    /// and a long thread is read from the end.
    static let servedRows = 100
    /// How many are kept in the store of a session whose agent writes no
    /// log the rest could be read from.
    static let keptWithoutALog = 1000
    /// How many rows go in each page after that: earlier ones, and the
    /// changes a client that is behind catches up on.
    static let pageRows = 100
    /// How many rows are held here at most, of a session that goes on:
    /// past it the oldest go, down to `servedRows`. The store has every
    /// row, and pages before the first held are read from it.
    static let heldRows = 200

    var transcriptEnvelope: Envelope { transcriptEnvelope(since: nil) }

    /// Everything that is not the record, in one piece.
    var ephemeralEnvelope: Envelope {
        .ephemeral(session: info.id, turn: currentTurn, status: turnStatus,
                   activity: activity, busy: info.busy, approval: info.pendingApproval, queued: info.queued, notice: notice, signIn: signIn?.url)
    }
}

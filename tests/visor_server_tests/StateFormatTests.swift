// The format of what the server keeps (StateFormat): what is kept, field by
// field, as the format's number was last decided on. A change to any of it
// fails here until somebody has: whether an older build still reads it, and
// whether what it passes over is a limit.
//
// Looked into: a session and its info, the settings and the types in them
// that hold access or limits, and the data folder's other files an older
// build reads: admin.json and its trail, the mail and what waits for another
// server, the devices pushes go to, a Super Compact job, and the two files
// the owner writes. Any other type is named only, and an enum's cases aren't
// seen: a change inside one is for its author to think of.
//
// Not here, for no older build depends on their fields:
// - commands.json, models.json, accounts.json, the message cache: made again
//   from the agents.
// - agent-proxy/last-good.json: a copy of the settings, listed as those; the
//   certificates and logs beside it aren't Visor's own format.
// - agents/<kind>.env: the owner's lines of KEY=VALUE, with no fields.
// - mail-files/: the files themselves; what is known of each is in its
//   message (MailFile).
// - migrations/: a move's files under way; what they are is held in memory,
//   so a restart ends the move.
// - backups/: read only when somebody asks for one to be restored, which
//   holds it to what a move between two versions takes.
// - volume-room.json, relaunch-watch.lock, relaunch-rollback.txt: about this
//   run and the last.
// - sessions.json: from before the store, only ever read.
// - The containers' disks and the files beside them: the container engine's,
//   whose own checks refuse a disk that isn't theirs.

import Foundation
import VisorAgentProxy
import VisorProtocol
@testable import VisorServer
import Testing

@MainActor @Suite struct StateFormatTests {
    /// The stored properties of `value`, nil ones too, each with its type,
    /// after `name`.
    private func fields(_ name: String, _ value: Any) -> [String] {
        Mirror(reflecting: value).children.compactMap { child in child.label.map { "\(name) \($0): \(type(of: child.value))" } }
    }

    private var sessions: [String] {
        let info = SessionInfo(id: "s", agent: .claude, cwd: "/tmp", title: "T", created: 0)
        return fields("session", StoredSession(info: info, entries: [], resumeID: nil, shape: nil)) + fields("info", info)
    }

    /// The settings, and the types in them that hold access or limits.
    private var settings: [String] {
        fields("settings", ServerSettings())
            + fields("agentProxy", AgentProxySettings())
            + fields("agentProxy.mcp", AgentProxySettings.MCP())
            + fields("agentProxy.mcp.upstream", AgentProxySettings.Upstream(name: "u", url: "https://example.com"))
            + fields("agentProxy.dns", AgentProxySettings.DNS())
            + fields("agentProxy.dialIn", AgentProxySettings.DialIn(name: "d", port: 1))
            + fields("agentProxy.entry", AgentProxySettings.Entry(name: "e", url: "https://example.com"))
            + fields("agentProxy.entry.auth", AgentProxySettings.Entry.Auth(header: "h", token: "t"))
            + fields("mcpEndpoint", MCPEndpoint(name: "m", url: "https://example.com"))
            + fields("mcpEndpoint.header", MCPEndpoint.Header(name: "h"))
            + fields("container", ContainerSettings())
            + fields("container.boxes", ContainerBoxes())
            + fields("container.image", ContainerImageSetting())
            + fields("container.agentProgram", AgentProgramChoice())
            + fields("container.disk", ContainerReadOnlyDisk(path: "/a", place: "/b", sha256: "", size: 0, inode: 0, ctimeNanos: 0))
    }

    /// The data folder's other files.
    private func files() throws -> [String] {
        let end = RelayEndpoint(server: "a", session: "b")
        let message = RelayMessage(id: "m", kind: .send, from: end, to: end, created: 0, expires: 0)
        let app = try JSONDecoder().decode(AdminApp.self, from: Data(#"{"name": "n", "bundle": "b"}"#.utf8))
        let gate = GateRules.standard
        return fields("admin.json", AdminPlacement(id: "p", session: "s", title: "T", movedBy: "m", at: 0))
            + fields("admin-audit.jsonl", AdminAuditEntry(at: 0, event: .movedIn, request: "", session: "s", title: "T", by: "b"))
            + fields("mailbox", Mailbox())
            + fields("mailbox.message", MailMessage(id: "m", from: end, to: end, text: "", sent: 0, state: .delivered, changed: 0))
            + fields("mailbox.message.file", MailFile(name: "f", size: 0, sha256: "", expires: 0))
            + fields("relay-outbox.json", RelayRecord(message: message, status: .waiting, result: "", updated: 0))
            + fields("relay-outbox.json message", message)
            + fields("relay endpoint", end)
            + fields("relay-ledger.json", RelayLedgerEntry(receipt: RelayReceipt(message: "m", outcome: .sent), at: 0))
            + fields("relay-ledger.json receipt", RelayReceipt(message: "m", outcome: .sent))
            + fields("push.json", PushDevice(token: "t", platform: "p", environment: "e", topic: "t", registered: 0))
            + fields("super-compact job.json", SuperCompactJob(id: "j", session: "s", conversation: "c", title: "T", source: "/a", sourceBytes: 0,
                                                               folder: "/b", settings: SuperCompactSettings(), now: 0))
            + fields("admin-apps.json", app)
            + fields("gate.json", gate)
            + fields("gate.json merge", gate.merge)
            + fields("gate.json dispatch", gate.dispatch)
            + fields("gate.json mainDispatch", gate.mainDispatch)
            + fields("gate.json branchDispatch", gate.branchDispatch)
    }

    @Test func whatIsKeptIsAsTheFormatWasDecidedOn() throws {
        let kept = try ["store's schema \(SessionStore.schemaVersion)"] + sessions + settings + files()
        let recorded = Self.recorded.split(separator: "\n").map(String.init)
        let added = kept.filter { !recorded.contains($0) }, gone = recorded.filter { !kept.contains($0) }
        #expect(added.isEmpty && gone.isEmpty, """
        What the server keeps has changed. Would an older build misread or refuse it, or would its passing over a new \
        field give anyone more access or lose what protects data (StateFormat.current's rule)? Then raise \
        StateFormat.current. Either way, bring the list here up to date.
        New:
        \(added.joined(separator: "\n"))
        Gone:
        \(gone.joined(separator: "\n"))
        """)
        #expect(StateFormat.current == 2)
    }

    /// Format 2, from 0.118.
    private static let recorded = """
    store's schema 1
    session info: SessionInfo
    session entries: Array<TranscriptEntry>
    session resumeID: Optional<String>
    session shape: Optional<Int>
    session interrupted: Optional<Bool>
    session agentPID: Optional<Int32>
    session shownPrompts: Optional<Array<String>>
    session notice: Optional<String>
    session queuedImages: Optional<Array<Array<String>>>
    session queuedOrigins: Optional<Array<TurnOrigin>>
    session reportedUsage: Optional<SessionUsage>
    session host: Optional<HostPathAgent>
    session head: Optional<String>
    session leaf: Optional<String>
    session otherBranch: Optional<String>
    session branchKept: Optional<Bool>
    session fork: Optional<PendingFork>
    session watchedSubagents: Optional<Array<String>>
    session closedSubagents: Optional<Array<String>>
    session mcpSwitched: Optional<Dictionary<String, Bool>>
    session mailbox: Optional<Mailbox>
    session driven: Optional<Bool>
    session move: Optional<AgentJobMove>
    session heldByContainer: Optional<Bool>
    session toldOfDisk: Optional<String>
    session moreBefore: Optional<Bool>
    session follows: Optional<String>
    session wakeUps: Optional<Array<WakeUp>>
    info id: String
    info agent: AgentKind
    info route: Optional<AgentRoute>
    info cwd: String
    info title: String
    info busy: Bool
    info pendingApproval: Optional<ApprovalRequest>
    info ended: Bool
    info skipPermissions: Bool
    info archived: Bool
    info resumeCommand: Optional<String>
    info model: Optional<String>
    info reportedModel: Optional<String>
    info modelAsked: Optional<Bool>
    info modelRefused: Optional<String>
    info wrapperVersion: Optional<String>
    info effort: Optional<String>
    info contextUsed: Optional<Int>
    info contextLimit: Optional<Int>
    info contextCompacted: Optional<Int>
    info usage: Optional<SessionUsage>
    info queued: Array<String>
    info delivered: Array<String>
    info created: Double
    info preview: Optional<String>
    info updated: Optional<Double>
    info goal: Optional<String>
    info loopWake: Optional<Double>
    info loopCron: Optional<String>
    info background: Array<StatusItem>
    info turn: Optional<TurnState>
    info memory: Optional<Int64>
    info otherBranch: Optional<String>
    info agentState: Optional<AgentState>
    info container: Optional<SessionContainer>
    info system: Optional<String>
    info inContainer: Optional<Bool>
    info parent: Optional<String>
    info origin: Optional<SessionOrigin>
    info side: Array<SideQuestion>
    info subagents: Array<SubagentInfo>
    info mcp: Array<MCPSwitch>
    info unreadMail: Int
    info mailChanged: Optional<Double>
    info notifications: Bool
    info notificationsOff: Optional<Array<String>>
    info notification: Optional<SessionNotification>
    info turnOrigin: Optional<TurnOrigin>
    info continuedAs: Optional<String>
    info continuedFrom: Optional<String>
    info placement: Optional<SessionPlacement>
    info adminContainer: Optional<Bool>
    info adminPlacement: Optional<AdminPlacement>
    info boxBytes: Optional<Double>
    info actsAsOwner: Optional<Bool>
    info pin: Optional<Bool>
    settings lan: Bool
    settings vpn: Bool
    settings sshEnabled: Bool
    settings tlsIdentityPath: String
    settings proxyEnabled: Bool
    settings publicAddress: String
    settings frontPaths: Array<String>
    settings serverID: String
    settings authentication: String
    settings standalone: Bool
    settings clientsKeepMessages: Bool
    settings mcpEndpoints: Array<MCPEndpoint>
    settings pushProxy: String
    settings runnerTokensRequired: Bool
    settings agentProxy: Optional<AgentProxySettings>
    settings superCompact: Optional<SuperCompactSettings>
    settings container: Optional<ContainerSettings>
    settings adminContainer: Optional<ContainerSettings>
    agentProxy mcp: Optional<MCP>
    agentProxy relayPort: Optional<Int>
    agentProxy egressAllow: Array<String>
    agentProxy dns: Optional<DNS>
    agentProxy dialIns: Array<DialIn>
    agentProxy maxConnections: Optional<Int>
    agentProxy maxConnectionsPerLease: Optional<Int>
    agentProxy egressLog: Optional<String>
    agentProxy caCertificate: Optional<String>
    agentProxy gateRules: Optional<String>
    agentProxy entries: Array<Entry>
    agentProxy.mcp port: Int
    agentProxy.mcp upstreams: Array<Upstream>
    agentProxy.mcp.upstream name: String
    agentProxy.mcp.upstream url: String
    agentProxy.mcp.upstream headers: Dictionary<String, String>
    agentProxy.mcp.upstream secretHeaders: Array<String>
    agentProxy.mcp.upstream withheldTools: Array<String>
    agentProxy.mcp.upstream containerHost: Optional<String>
    agentProxy.dns tailnetSuffixes: Optional<Array<String>>
    agentProxy.dns tailnet: Optional<Array<String>>
    agentProxy.dns fallbacks: Optional<Array<String>>
    agentProxy.dialIn name: String
    agentProxy.dialIn port: Int
    agentProxy.dialIn hostPort: Int
    agentProxy.dialIn address: Optional<String>
    agentProxy.entry name: String
    agentProxy.entry url: String
    agentProxy.entry auth: Optional<Auth>
    agentProxy.entry headers: Dictionary<String, String>
    agentProxy.entry withheldTools: Array<String>
    agentProxy.entry containerHost: Optional<String>
    agentProxy.entry mcp: Bool
    agentProxy.entry readOnly: Bool
    agentProxy.entry paths: Array<String>
    agentProxy.entry query: Bool
    agentProxy.entry containers: Array<String>
    agentProxy.entry sessions: Optional<Array<String>>
    agentProxy.entry elsewhereOnly: Bool
    agentProxy.entry.auth header: String
    agentProxy.entry.auth token: String
    agentProxy.entry.auth prefix: Optional<String>
    agentProxy.entry.auth sessionHeader: Optional<String>
    mcpEndpoint name: String
    mcpEndpoint url: String
    mcpEndpoint headers: Array<Header>
    mcpEndpoint onByDefault: Bool
    mcpEndpoint secretKeys: Dictionary<String, String>
    mcpEndpoint.header name: String
    mcpEndpoint.header value: String
    mcpEndpoint.header secret: Bool
    container enabled: Bool
    container cpus: Optional<Int>
    container memoryGiB: Optional<Int>
    container diskGiB: Optional<Int>
    container rosetta: Bool
    container boxes: Optional<ContainerBoxes>
    container sessionMemoryGiB: Optional<Int>
    container idleMinutes: Int
    container imageDigest: Optional<String>
    container image: Optional<ContainerImageSetting>
    container checkouts: Optional<String>
    container gitEmail: Optional<String>
    container bazelrc: Optional<String>
    container agentPrograms: Dictionary<String, AgentProgramChoice>
    container disks: Array<ContainerReadOnlyDisk>
    container.boxes folder: String
    container.boxes shown: Array<String>
    container.image address: String
    container.image user: String
    container.image authority: String
    container.agentProgram version: Optional<String>
    container.agentProgram previous: Optional<String>
    container.agentProgram kept: Bool
    container.disk path: String
    container.disk place: String
    container.disk sha256: String
    container.disk size: UInt64
    container.disk inode: UInt64
    container.disk ctimeNanos: Int64
    admin.json id: String
    admin.json session: String
    admin.json title: String
    admin.json movedBy: String
    admin.json at: Double
    admin.json until: Optional<Double>
    admin.json state: State
    admin.json ended: Optional<Double>
    admin.json endedBy: Optional<String>
    admin.json why: Optional<String>
    admin.json mayAdminister: Optional<Bool>
    admin-audit.jsonl at: Double
    admin-audit.jsonl event: Event
    admin-audit.jsonl request: String
    admin-audit.jsonl session: String
    admin-audit.jsonl title: String
    admin-audit.jsonl by: String
    admin-audit.jsonl detail: String
    mailbox inbox: Array<MailMessage>
    mailbox outbox: Array<MailMessage>
    mailbox.message id: String
    mailbox.message from: RelayEndpoint
    mailbox.message to: RelayEndpoint
    mailbox.message text: String
    mailbox.message sent: Double
    mailbox.message state: State
    mailbox.message changed: Double
    mailbox.message problem: Optional<String>
    mailbox.message file: Optional<MailFile>
    mailbox.message.file name: String
    mailbox.message.file size: Int
    mailbox.message.file sha256: String
    mailbox.message.file expires: Double
    mailbox.message.file taken: Optional<Double>
    relay-outbox.json message: RelayMessage
    relay-outbox.json status: Status
    relay-outbox.json result: String
    relay-outbox.json updated: Double
    relay-outbox.json message id: String
    relay-outbox.json message kind: Kind
    relay-outbox.json message from: RelayEndpoint
    relay-outbox.json message to: RelayEndpoint
    relay-outbox.json message text: String
    relay-outbox.json message rows: Int
    relay-outbox.json message created: Double
    relay-outbox.json message expires: Double
    relay-outbox.json message marked: Optional<Bool>
    relay endpoint server: String
    relay endpoint serverName: String
    relay endpoint session: String
    relay endpoint sessionName: String
    relay-ledger.json receipt: RelayReceipt
    relay-ledger.json at: Double
    relay-ledger.json receipt message: String
    relay-ledger.json receipt outcome: Outcome
    relay-ledger.json receipt text: String
    push.json token: String
    push.json platform: String
    push.json environment: String
    push.json topic: String
    push.json registered: Double
    push.json muted: Optional<Array<String>>
    super-compact job.json type: String
    super-compact job.json id: String
    super-compact job.json session: String
    super-compact job.json conversation: String
    super-compact job.json title: String
    super-compact job.json source: String
    super-compact job.json sourceBytes: Int
    super-compact job.json folder: String
    super-compact job.json phase: Phase
    super-compact job.json failedIn: Optional<Phase>
    super-compact job.json chunk: Int
    super-compact job.json chunks: Int
    super-compact job.json filteredCharacters: Int
    super-compact job.json mergeStep: Int
    super-compact job.json mergeSteps: Int
    super-compact job.json settings: SuperCompactSettings
    super-compact job.json error: Optional<String>
    super-compact job.json warnings: Array<String>
    super-compact job.json handoff: Optional<String>
    super-compact job.json continuedAs: Optional<String>
    super-compact job.json discarded: Optional<Double>
    super-compact job.json started: Double
    super-compact job.json updated: Double
    super-compact job.json finished: Optional<Double>
    admin-apps.json name: String
    admin-apps.json bundle: String
    admin-apps.json agent: Optional<String>
    admin-apps.json repository: Optional<String>
    admin-apps.json health: Optional<String>
    admin-apps.json reopen: Reopen
    gate.json repositories: Array<String>
    gate.json protectedBranches: Array<String>
    gate.json protectDefaultBranch: Bool
    gate.json merge: Merge
    gate.json rerunEvents: Array<String>
    gate.json dispatch: Dispatch
    gate.json forcePushToOwnBranches: Bool
    gate.json ownBranchPrefixes: Array<String>
    gate.json dispatchableWorkflows: Array<String>
    gate.json mainDispatch: MainDispatch
    gate.json branchDispatch: BranchDispatch
    gate.json merge methods: Array<String>
    gate.json merge passingConclusions: Array<String>
    gate.json merge codeOwners: Bool
    gate.json dispatch maxInputs: Int
    gate.json dispatch maxValueLength: Int
    gate.json mainDispatch perHour: Int
    gate.json mainDispatch workflows: Dictionary<String, Dictionary<String, Array<String>>>
    gate.json branchDispatch workflows: Dictionary<String, Dictionary<String, Array<String>>>
    """
}

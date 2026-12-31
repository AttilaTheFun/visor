// The server: one listener for the WebSocket and the REST side (on
// loopback, or on every interface when the network is to reach it), a
// password on each caller, and the protocol's envelopes routed to the
// sessions (SessionRecord.swift), each of which is one agent. Sessions
// are written down and outlive the app.

import ClaudeTranscript
import Foundation
import MessageCache
import Observation
import VisorAgent
import VisorProtocol
import VisorSystem

@MainActor
@Observable
public final class VisorServer {
    /// The one server of the menu bar app.
    public static let shared = VisorServer()

    public internal(set) var sessions: [SessionRecord] = [] {
        // A session added has the MCP servers passed on to it.
        didSet { fillMCPSwitches() }
    }

    public internal(set) var clientCount = 0

    public internal(set) var listening = false
    /// It couldn't, when it last tried (`lastError`), though it was to.
    var couldNotListen = false

    public internal(set) var lastError: String?
    /// An update that did not stay up and was rolled back, as the
    /// relauncher said (VisorServer+Rollback.swift): shown until the next
    /// update.
    public internal(set) var updateNotice: String?
    /// Required: the server does not listen without one. Every client and
    /// every tool on this computer signs in with it; the connection code
    /// carries it.
    public var password: String {
        didSet {
            if !holdingReadPassword {
                Self.secrets.set("password", password)
                // One set meanwhile ends the wait for the kept one.
                if passwordUnreadable != nil, !password.isEmpty { passwordSetWhileUnreadable() }
                if !oldValue.isEmpty, password != oldValue { endPasswordSignIns() }
            }
            if listener == nil, !password.isEmpty { start() }
        }
    }

    /// Why the kept password couldn't be read at the start (a locked login
    /// keychain, an item that doesn't trust this build), until it reads:
    /// the port is served meanwhile and every sign-in with a password is
    /// refused (VisorServer+PasswordUnreadable), never "no password set".
    var passwordUnreadable: String?
    /// The task reading it again while it can't be read.
    var passwordReread: Task<Void, Never>?
    /// While the password is set from a read, not by a person: not
    /// written back.
    var holdingReadPassword = false

    /// Where the password is kept: the system's place for secrets (the
    /// platform's); tests swap in their own.
    package static var secrets: any SecretStore = ServerPlatform.current.secrets

    /// How the server is reached (ServerSettings): kept as set, and
    /// listened by again when how it listens changes.
    public var settings: ServerSettings = ServerSettings.kept(at: VisorServer.settingsURL) {
        didSet {
            guard settings != oldValue else { return }
            settings.keep(at: Self.settingsURL)
            if settings.reachableFromNetwork != oldValue.reachableFromNetwork || settings.tlsIdentityPath != oldValue.tlsIdentityPath
                || settings.sshEnabled != oldValue.sshEnabled {
                listenAgain()
            }
            if settings.lan != oldValue.lan || settings.vpn != oldValue.vpn { refusedPaths.removeAll() }
            // Asking nothing: a server with no password yet starts now.
            if settings.asksNothing, !oldValue.asksNothing, listener == nil { start() }
            if settings.mcpEndpoints != oldValue.mcpEndpoints || settings.agentProxy != oldValue.agentProxy {
                fillMCPSwitches()
                broadcastSessions()
            }
            if settings.container != oldValue.container || settings.adminContainer != oldValue.adminContainer
                || settings.agentProxy != oldValue.agentProxy { containerSettingsChanged() }
        }
    }
    /// The Sessions container's engine (VisorServer+Container), given by a
    /// Mac's background server; none elsewhere. Told of the settings as
    /// it's given.
    public var sessionsContainer: (any SessionsContainer)? {
        didSet {
            containerSettingsChanged()
            // The sessions placed in it, read before it was given: their
            // agents started in it now.
            if sessionsContainer != nil { resumeContainerSessions() }
            // Their files, on its Sessions volume, to page back in.
            for record in sessions where isInContainer(record) { indexForPaging(record) }
        }
    }
    /// The admin container's engine (VisorServer+Container, docs/containers.md,
    /// "The admin container"), beside the Sessions container's: given by a
    /// Mac's background server; none elsewhere. A session is placed in it
    /// only by a move into it (VisorServer+AdminPlacements).
    public var adminContainer: (any SessionsContainer)? {
        didSet {
            containerSettingsChanged()
            // Its sessions' placements looked at first (one ended while the
            // server was down is taken out), then those placed in it, read
            // before it was given, started.
            if adminContainer != nil {
                takeUpAdmin()
                resumeContainerSessions()
            }
        }
    }
    /// What each client connected here last said it is connected to, by
    /// the client's id (VisorServer+Directory.swift).
    var directory: [String: ClientDirectoryEntry] = [:]
    /// What the agents here sent to sessions on other servers, by message
    /// id, until a client carries each and brings back what became of it
    /// (VisorServer+RelayOutbox.swift).
    var relayOutbox: [String: RelayRecord] = VisorServer.keptRelayOutbox()
    /// What became of each message carried here from another server, by
    /// its id, so one carried twice is taken once
    /// (VisorServer+RelayDelivery.swift).
    var relayLedger: [String: RelayLedgerEntry] = VisorServer.keptRelayLedger()
    /// Agents waiting to hear what became of a message they sent
    /// elsewhere: by message id, then by waiter.
    var relayWaiters: [String: [String: (RelayRecord) -> Void]] = [:]
    /// Sessions moving to other servers, by their offers' tokens, and
    /// moving here, by their plans' ids (VisorServer+Migration.swift).
    var migrationsOut: [String: OutgoingMigration] = [:]
    var migrationsIn: [String: IncomingMigration] = [:]
    /// Session archives being uploaded to import, by their tokens
    /// (VisorServer+SessionArchive.swift).
    var importsIn: [String: IncomingImport] = [:]
    /// The bytes free on the disk a URL is on, which a move here must fit
    /// (VisorServer+MigrationSize.swift): the system's word, or a test's.
    var freeBytes: (URL) -> Int? = { VisorServer.systemFreeBytes($0) }
    /// This computer's cores and memory, which the Sessions container's
    /// CPUs and memory must fit (VisorServer+ContainerResources): the
    /// system's word, or a test's.
    var hostResources: () -> (cores: Int, memoryBytes: UInt64) = {
        (ProcessInfo.processInfo.activeProcessorCount, ProcessInfo.processInfo.physicalMemory)
    }
    /// Reads a read-only disk's file for the add and Check Again routes
    /// (VisorServer+ContainerReadOnlyDisks): the Mac's binary gives the engine's
    /// one reader; nil without an engine (Linux, a test without one), where the
    /// routes say the container runs on a Mac.
    public var readOnlyDiskReader: (any ReadOnlyDiskReading)?
    /// A folder for each session (VISOR_SESSIONS_DIR): nil where sessions
    /// work where they are asked to.
    public var sessionFolders: SessionFolders?
    /// Where a session moved here from another computer, and a Super
    /// Compact's new session, gets its folder (`<root>/<Agent>/<id>`) when
    /// the server keeps no folder for each session: the Sessions volume on
    /// a Mac that has one (Visor.app's), else nil, the data folder's
    /// `Sessions/` (VisorServer+MigrationArrival).
    public var arrivalRoot: String?
    /// The front this server sits behind when its auth is `none`
    /// (VISOR_TRUST and the headers it names): why a request is let in,
    /// and whom it names. Nil: anyone who reaches it, as `owner`.
    public var front: FrontTrust?
    /// Addresses connections were refused on (a path that is off), each
    /// logged once.
    var refusedPaths: Set<String> = []

    /// The slash commands each agent listed when it last ran (VisorServer+Commands.swift).
    var knownCommands: [AgentKind: [SlashCommand]] = [:]
    /// How each agent is paid for and how near its limits it is, as its
    /// sessions last said; read from disk when first wanted.
    var knownAccounts: [AgentKind: AgentAccount]?
    /// Each agent's last read of its account outright, and when it began
    /// (VisorServer+Accounts.swift).
    var accountReads: [AgentKind: (started: Double, task: Task<Void, Never>)] = [:]

    /// The devices that asked for pushes, what each session last looked like,
    /// and what sends them (VisorServer+Push.swift).
    var pushDevices: [PushDevice] = VisorServer.keptPushDevices()

    var pushStates: [String: PushState] = [:]

    let apnsSender = APNsSender()
    /// Counts up when the APNs key is set: what a view showing it watches.
    var apnsKeyChanges = 0

    /// Told each push as it is decided, before anything is sent (tests).
    var onPush: ((_ title: String, _ body: String, _ session: String, _ kind: String) -> Void)?
    /// Told of each silent push of a session's state (tests listen).
    var onStatusPush: ((_ session: String, _ status: String) -> Void)?
    var modelsRefresh: Task<Void, Never>?
    /// An agent didn't answer when last asked for its models.
    var modelsUnanswered = false
    /// The agents are being asked for their models, and the Sessions
    /// container came up meanwhile: asked again right after.
    var modelsBeingAsked = false
    var modelsWantedAgain = false
    /// What asks this computer's Codex (keepModelsFresh); a test's own.
    @ObservationIgnored var askCodexModels: @Sendable () async -> ModelRefresh = { await CodexHarness.refreshModels() }
    /// Approvals left waiting, said again (VisorServer+Push).
    var approvalReminders: Task<Void, Never>?
    /// The container's Codex sign-in kept fresh (VisorServer+ContainerCodexLogin).
    var codexRefresh: Task<Void, Never>?
    /// Wake-ups looked for (VisorServer+WakeUps).
    var wakeUpTimer: Task<Void, Never>?
    /// How the container's Codex sign-in stood at its last look; nil
    /// before one, or with no sign-in there.
    var codexSignIn: CodexSignInState?
    /// How many times `/login` has signed the Sessions container in to Codex
    /// since this server started (VisorServer+ContainerAccountChange).
    var containerCodexLogins = 0
    /// How Antigravity stood in the container at its last looks, the look
    /// under way, and where its installer is (tests: a stand-in's).
    var antigravity = AntigravityLook()
    var antigravityLooking: Task<Void, Never>?
    var antigravityInstallerAddress = VisorServer.antigravityInstaller
    /// The one read-only disk's file being read now (adding one, or Check
    /// Again); nil when none is. At most one at a time, so a second add or
    /// check waits for this one or Cancels it (VisorServer+ContainerReadOnlyDisks).
    var readOnlyDiskJob: ReadOnlyDiskJob?
    /// Tokens handed out by `hello` to clients the path (or the password)
    /// let in, for the socket's login; new each launch.
    var tokens: [String] = []
    /// Counts the changes of the password: a request held across one is
    /// looked at again before it's answered.
    var passwordChanges = 0
    /// Those of `tokens` handed out to a request the admin token let in (or
    /// one of these): gone when the admin token is rotated or reset.
    var adminHelloTokens: Set<String> = []
    /// The `hello` tokens the owner's own sign-in led to (isOwner).
    var ownerHelloTokens: Set<String> = []
    /// The wrong passwords each address showed, and those locked out for
    /// them (VisorServer+Access).
    var passwordThrottle = PasswordThrottle()

    public let port: UInt16

    var listener: (any Listener)?
    /// The socket file SSH clients reach, while `settings.sshEnabled`.
    var socketListener: (any Listener)?
    var http: HTTPServer?
    var connections: [ObjectIdentifier: ClientConnection] = [:]

    /// The agents' tokens, minted and verified with the signing keys kept
    /// with the secrets (AgentTokens): native sessions' and runners'
    /// agents'.
    package let agentTokens: AgentTokens
    /// The admin token's hash: kept with the secrets (the menu bar app's),
    /// or given at launch (the command-line server's:
    /// useAdminTokenGivenAtLaunch).
    package var adminToken: AdminToken
    /// Whether an emergency rotation of the signing keys (every other key
    /// dropped) may be asked over REST (`POST /api/keys/rotate
    /// {dropPrevious}`, `visor-server keys rotate --drop-previous`): the
    /// command-line server's, where there is no menu bar. Off in the menu
    /// bar app, whose menu is the only way (rotateSigningKeys).
    public var emergencyRotationOverREST = false
    /// What Visor.app shows at the socket file to be taken for itself, its
    /// menu and Settings (VisorServer+Access, `X-Visor-App-Key`): kept in
    /// the Mac's keychain, which gives it to Visor's own processes alone,
    /// and set by the Mac's binaries; nil elsewhere. While it is set, the
    /// socket file is listened on from the start, password or none, and
    /// whatever `sshEnabled` says (the app's way to its own server); and the
    /// menu's own calls, a reset of the admin token without it and an
    /// emergency rotation of the signing keys, are taken from it alone.
    public var appKey: String?
    /// The app key asked again, after a call at the socket file didn't show
    /// `appKey` (AppKeyKeeper.reconciled): the one kept now when it's
    /// another, taken as `appKey`; nil when there's nothing new. Set by the
    /// Mac's binaries beside `appKey`.
    public var appKeyAskedAgain: (@Sendable (String?) -> String?)?
    /// When it was last asked again: at most every few seconds
    /// (VisorServer+Access).
    var appKeyLastAsked: Date?
    /// When each driven session's agent was last restarted for a wrapper
    /// that dialled in with an expired token (resumeAfterExpiredToken).
    var expiredTokenResumes: [String: Date] = [:]
    /// Each session's last move onto the shipped agent-wrapper, by the
    /// server's own accord or restart_agent: the version it moved to, and
    /// when (VisorServer+WrapperUpdate).
    var wrapperMoves: [String: (version: String, at: Date)] = [:]
    /// Sessions whose agents move onto the shipped agent-wrapper once their
    /// turn has ended and nothing waits for them.
    /// By session id, since when.
    var wrapperMovesWaiting: [String: ContinuousClock.Instant] = [:]
    /// How long such a move waits for what an agent has in the background:
    /// some always have something there. Then it goes ahead between turns, and
    /// the next agent is told what that ended.
    var wrapperMoveWaitsForBackground: Duration = .seconds(3 * 3600)
    /// How long an agent whose background work has just ended has to begin
    /// the turn that tells it so before it counts as idle.
    var backgroundHeardWithin: Duration = .seconds(10)
    /// Driven sessions moving back whose runners' agents were asked to
    /// return their conversations, by session id (VisorServer+HandBack).
    var handingBack: [String: PendingHandBack] = [:]
    /// How long a move back waits for its runner's agent to begin returning
    /// its conversation before it carries on without it: 2 minutes.
    package var handBackWait: Duration = .seconds(120)
    /// How long it waits for a return that has begun to end: 5 minutes,
    /// the wrapper's own deadline for it (ConversationReturn.deadline).
    package var handBackReceiveWait: Duration = .seconds(300)
    /// How much a returned conversation may bring: a move's caps.
    package var handBackLimits = HandBackLimits()
    /// The admin placements and their trail (AdminPlacements), in the data
    /// folder beside the settings.
    @ObservationIgnored package lazy var adminPlacements = AdminPlacements(folder: VisorServer.settingsURL.deletingLastPathComponent())
    /// Files with messages being copied now, each by its message's id: by
    /// its sender's session while it is sent, by that id while it is taken.
    @ObservationIgnored var mailFilesUnderWay: [String: String] = [:]
    /// When their copies were last tidied (VisorServer+MailFiles).
    @ObservationIgnored var mailFilesTidied: Double = 0
    /// The runners' own tokens, which agent_protocol's Claim asks
    /// (RunnerTokens): kept with the secrets.
    package let runnerTokens: RunnerTokens

    /// Sessions this launch was asked to bring back into a running state:
    /// they were mid-turn when the app went away, and were named on the
    /// command line (or in VISOR_RESUME). Nudged once the listener is up.
    var pendingResumes: [String] = []
    /// The Super Compact job running, if one is: one at a time per server
    /// (VisorServer+SuperCompact).
    var superCompaction: SuperCompaction?
    /// What `claude auth status` in each container said last, and when
    /// (VisorServer+ContainerSignedIn).
    var containerClaudeSignIns: [PlacedContainer: (signedIn: Bool, asked: Date)] = [:]
    /// The same being asked for agents about to start there, once for all.
    var containerClaudeAsking: [PlacedContainer: Task<Bool?, Never>] = [:]
    /// The ways the Sessions container's agents can be started besides as
    /// themselves, as last asked there (VisorServer+ContainerRoutes); nil
    /// before it was, or since the container started again.
    var containerRoutes: ContainerRoutes?
    /// OpenRouter's public list of models, as last had, and what asks for it
    /// (openRouterList).
    var openRouterModels: (lists: OpenRouterLists, had: Date)?
    @ObservationIgnored var fetchOpenRouter: @Sendable (_ address: String) async -> Data? = { address in
        let request = OutgoingRequest(url: address, headers: ["User-Agent": "Visor"], timeout: 20)
        guard let answer = try? await ServerPlatform.current.fetching.fetch(request), answer.status == 200 else { return nil }
        return answer.body
    }
    /// The same being asked.
    var containerRoutesAsking: Task<Void, Never>?
    /// When the container last couldn't be asked, and since when it ran.
    var containerRoutesFailed: (at: Date, since: Double?)?
    /// What's known of the programs that can be updated in the Sessions
    /// container (VisorServer+ContainerPrograms), and the sessions whose
    /// agents start again once their turns end.
    var programLooks: [AgentKind: ProgramLook] = [:]
    var programMoves: Set<String> = []
    /// The containers' restarts asked for once none of their sessions works
    /// (VisorServer+IdleRestart), and how long one waits at most and how
    /// often it looks.
    var idleRestarts: [PlacedContainer: IdleRestart] = [:]
    /// The boxes that ran at the last look (VisorServer+Boxes), and when that was.
    var runningBoxes: [ContainerBox] = []
    var boxesLookedAt: ContinuousClock.Instant?
    var boxesMeasuredAt: ContinuousClock.Instant?
    @ObservationIgnored var idleRestartTiming: (limit: TimeInterval, look: Duration) = (3600, .seconds(2))
    /// How long an agent may take to run on another version, and the turn
    /// that tries it.
    @ObservationIgnored var programTrial: (start: Duration, turn: Duration) = (.seconds(120), .seconds(240))
    /// The containers' Claude accounts watched
    /// (VisorServer+ContainerAccountChange).
    var accountWatch: Task<Void, Never>?
    /// Each container's disk, as last looked at (VisorServer+ContainerDisk).
    var containerDisks: [PlacedContainer: ContainerDisk] = [:]

    public init(port: UInt16 = Envelope.defaultPort) {
        self.port = port
        let kept = Self.keptPassword()
        password = kept.password
        passwordUnreadable = kept.unreadable
        runnerTokens = RunnerTokens(secrets: Self.secrets)
        adminToken = AdminToken(keptIn: Self.secrets, keepingToken: Self.keepsAdminToken)
        // Its issuer is this server's id, made below the first time.
        agentTokens = AgentTokens(secrets: Self.secrets, issuer: "")
        Self.forgetRetiredSecrets()
        RetiredFiles.moveAside(in: HostFolders.dataFolder)
        KeptModels.load(from: Self.modelsURL)
        // gh_mcp retired: its settings out before agent-proxy reads them.
        let retired = settings.retireGitHubMCP()
        if !retired.isEmpty {
            settings.keep(at: Self.settingsURL)
            Self.log("gh_mcp is retired: " + retired.joined(separator: ", ") + " taken out of settings.json. Container sessions reach "
                + "GitHub through agent-proxy's relay as the GitHub App; native sessions use gh and git with this Mac's own sign-in")
        }
        // agent-proxy's MCP upstreams made entries, once (ServerSettings+Entries):
        // the settings before kept beside.
        var migrated = settings
        let moved = migrated.migrateUpstreamsToEntries()
        if !moved.isEmpty {
            // Only once the settings before are kept beside: else left as they are, and said.
            let before = Self.settingsURL.deletingLastPathComponent().appendingPathComponent("settings.json.before-entries")
            do {
                if !FileManager.default.fileExists(atPath: before.path) { try FileManager.default.copyItem(at: Self.settingsURL, to: before) }
                settings = migrated
                for line in moved { Self.log("agent-proxy: \(line)") }
            } catch {
                Self.log("agent-proxy: the upstreams weren't made entries: settings.json couldn't be kept beside as \(before.lastPathComponent) (\(error))")
            }
        }
        retireHostFiles()
        if settings.serverID.isEmpty { settings.serverID = UUID().uuidString.lowercased() }
        agentTokens.issuer = id
        loadSessions()
        takeRollbackNote()
    }

    /// The GitHub proxy's token for this server, kept with the secrets
    /// until its proxy setup was removed (visor#422): nothing reads it
    /// now, so it is deleted at load.
    nonisolated static let retiredGitHubProxyTokenKey = "github.proxyToken"

    /// Deletes the secrets no part of the server reads any more.
    static func forgetRetiredSecrets() {
        secrets.set(retiredGitHubProxyTokenKey, nil)
        secrets.set(retiredRunnerAgentTokensKey, nil)
        for key in retiredHostAgentTokensKeys { secrets.set(key, nil) }
    }

    /// The tokens agents on the old host path held before each had a JWT:
    /// the shared one of 0.59 and earlier, and each session's random one of
    /// 0.60 and 0.61 (#421, #441). No agent holds one any more.
    nonisolated static let retiredHostAgentTokensKeys = ["agentToken", "sessionAgentTokens"]

    /// The runners' agents' random tokens #438 kept before they were JWTs
    /// (never deployed): nothing reads them.
    nonisolated static let retiredRunnerAgentTokensKey = "runnerAgentTokens"

    /// The connection code a client takes to add this computer in one
    /// step: its name, its address, the password. Nil until there is an
    /// address to give and a password is set.
    public var connectionCode: ConnectionCode? {
        guard !password.isEmpty, let address = reachableAddress else { return nil }
        // Standing alone: the one address, none of the others.
        return ConnectionCode(name: hostName, host: address, password: password, id: id, paths: isStandalone ? [] : ownAddresses,
                              auth: settings.authentication)
    }

    /// Whether the server stands alone (`ServerSettings.standalone`, or
    /// VISOR_STANDALONE=1 in its environment, for a server a sandbox
    /// starts).
    public var isStandalone: Bool {
        settings.standalone || ProcessInfo.processInfo.environment["VISOR_STANDALONE"] == "1"
    }

    /// The platform's data directory (on a Mac /Volumes/Visor/Data, or
    /// ~/Library/Application Support/Visor without the volume), where the
    /// sessions' store is, and the rest of what the server keeps.
    /// Tests point this at a scratch folder: a server built over the real
    /// store ends the agents it records as orphans of a previous life.
    static var storeRoot: URL? {
        get { HostFolders.dataRoot }
        set { HostFolders.dataRoot = newValue }
    }
    /// The sessions' store: server.sqlite in the data directory
    /// (SessionStore; sessions.json before 0.74, imported once:
    /// VisorServer+SessionImport).
    static var storeURL: URL { HostFolders.dataFolder.appendingPathComponent("server.sqlite", isDirectory: false) }

    /// Beside the sessions: the slash commands each agent last listed.
    static var commandsURL: URL { storeURL.deletingLastPathComponent().appendingPathComponent("commands.json", isDirectory: false) }
    /// And each agent's models, as it last answered (KeptModels).
    static var modelsURL: URL { storeURL.deletingLastPathComponent().appendingPathComponent("models.json", isDirectory: false) }
    /// And each agent's account, as its sessions last said.
    static var accountsURL: URL { storeURL.deletingLastPathComponent().appendingPathComponent("accounts.json", isDirectory: false) }

    /// What a session is told when its turn was cut off by a restart. It
    /// arrives as a user turn, which is what it is: the agent's own process
    /// is gone, and only a new turn can start it again.
    static let resumeNudge = """
        [Visor] The Visor server restarted while you were working, so that turn was cut short \
        and whatever you were part-way through did not finish. Pick it up from where you left \
        off, checking the state of anything you had started before you carry on.
        """

    /// What a session is told when a restart stopped what its agent had
    /// running in the background (`labels`: its shells, monitors and
    /// subagents), though no turn was cut short. Claude Code says only
    /// "stopped" of them and starts no turn, so without this a session that
    /// waited on one (a CI watch, a timer) would wait on for good.
    /// `what` happened: the server or its container restarted, or it ended itself.
    static func backgroundNudge(_ labels: [String], when what: String = "The Visor server restarted, and your agent with it") -> String {
        "[Visor] \(what), so what you had running in the background stopped and will not report its end:\n" + lost(labels)
    }

    private static func lost(_ labels: [String]) -> String {
        let named = labels.prefix(10).map { "- \($0)" }.joined(separator: "\n")
        let more = labels.count > 10 ? "\n- and \(labels.count - 10) more" : ""
        return """
            \(named)\(more)
            Check where each one had got to, start again what still needs to run, and carry on with what you were \
            waiting on it for.
            """
    }

    /// `nudge`, of a turn cut short, with what the agent had running in the
    /// background besides (`labels`, if any): its next one hears of both.
    static func cutNudge(_ nudge: String, losing labels: [String]) -> String {
        labels.isEmpty ? nudge : nudge + "\n\nWhat you had running in the background stopped too, and will not report its end:\n" + lost(labels)
    }

    /// What a session in a container is told when that restarted under it.
    static let containerNudge = """
        [Visor] The container you run in restarted while you were working, so that turn was cut short \
        and whatever you were part-way through did not finish. Pick it up from where you left \
        off, checking the state of anything you had started before you carry on.
        """

    /// What a session is told when its agent ended at work, by itself:
    /// `why`, as far as that's known.
    static func endedNudge(_ why: String?) -> String {
        """
        [Visor] Your process ended while you were working, and was started again, so that turn was cut short \
        and whatever you were part-way through did not finish. \(why.map { "What is known of why: \($0) " } ?? "")\
        Pick it up from where you left off, checking the state of anything you had started. Don't simply run again what may \
        have ended it: if memory ran out, use less (a build with fewer jobs, say).
        """
    }

    /// What an agent restarted from a client is told, when it was working.
    static let restartNudge = """
        [Visor] Your process was restarted from Visor while you were working, so that turn was cut \
        short and whatever you were part-way through did not finish. Pick it up from where you left \
        off, checking the state of anything you had started before you carry on.
        """

    /// False once a store failed to open or decode: nothing is written
    /// until the app is restarted against one it understands.
    var storeIsReadable = true
    /// The sessions' store, opened as the sessions are first read; nil if
    /// it couldn't be.
    @ObservationIgnored var sessionStore: SessionStore?
    /// Each session's row as it was last written or read, by id: what a
    /// save compares the sessions with, to write only those that changed.
    @ObservationIgnored var writtenRows: [String: SessionStore.Row] = [:]

    /// The last write of the sessions failed; cleared by the next that works.
    var savingFailed = false

    /// The agents the server serves; a host assigns its own before start.
    public var harnesses: AgentHarnesses = .standard
    /// The other ways a harness's agent can be started here; a test says its own.
    @ObservationIgnored var agentRoutes: (any AgentHarness) -> [AgentRouteCatalog] = { $0.routes }
    /// The MCP servers passed on to the sessions' agents, and each
    /// session's conversation with them.
    let mcpProxy = MCPProxy()

    public var hostName: String { ServerPlatform.current.host.name }

    /// The HTTP API: the same commands as the WebSocket, one request each,
    /// with the password as a bearer token. Paths may carry whatever a
    /// front mounted the API under, before `/api`.
    ///   GET    /sessions                       the host, its sessions, the model catalogs
    ///   POST   /sessions                       start {id?, agent, cwd, title, skipPermissions}
    ///   POST   /sessions/{id}/send             {text}
    ///   POST   /sessions/{id}/stop|archive|unarchive
    ///   POST   /sessions/{id}/permissions      {skipPermissions}
    ///   POST   /sessions/{id}/settings         {model?, effort?}
    ///   POST   /sessions/{id}/approve          {id, allow}
    ///   DELETE /sessions/{id}
    /// Transcript syncing over HTTP: a client asks for the rows past the
    /// revision it has, and the answer waits — up to a while — until the
    /// rows change, so a client is never told nothing new when there is.
    /// The transcript is the record; the socket carries only what streams.
    var transcriptWaiters: [String: [(revision: Int, generation: Int, respond: (HTTPResponse) -> Void)]] = [:]

    static let transcriptHold: TimeInterval = 25

    /// The list of sessions' revision, counting up with each change, and
    /// those holding for the next (VisorServer+Polling).
    var sessionsRevision = 1
    var sessionsWaiters: [(HTTPResponse) -> Void] = []
    /// Those holding for a session's ephemeral state to change, by session.
    var stateWaiters: [String: [(HTTPResponse) -> Void]] = [:]

    /// The list, once, after a burst: a turn writes a row per tool call.
    var sessionsBroadcastPending = false

    /// The process of a driven session as it is loaded (VisorDriver's:
    /// the wrapper's stream, waiting for it to dial again). None where no
    /// driver runs: such a session's agent runs here instead.
    package var drivenProcess: (@MainActor (SessionInfo) -> AgentProcess)?
    /// How long a tool call's turn state is shown at least (TurnPacer):
    /// none, for a test that follows each change as it is told.
    package var toolHeld: Duration = TurnPacer.toolHeld
    /// Where jobs for runners go (`POST /api/jobs`): VisorDriver's
    /// dispatcher. None where no dispatcher runs.
    package var jobs: (any AgentJobQueue)?
    /// Who a container's agents commit as, asked of the agent-proxy in this
    /// process (VisorServer+ContainerGitIdentity): the Sessions container's,
    /// the GitHub App's bot; the admin container's, the owner. None, or nil
    /// from it: no git identity is given.
    /// Set once agent-proxy is folded in, after the server's start: an
    /// agent started before then waits for it, with
    /// `containerGitIdentityExpected`.
    /// Whether the admin container's GitHub acts as the owner now, and as
    /// whom (the Mac's shared sign-in, asked of the app: OwnerGitHub); nil
    /// where this server can't say. Said in `GET /api/admin-sessions`.
    @ObservationIgnored public var ownerGitHub: (@Sendable () async -> OwnerGitHubStanding)?
    /// The computer's apps, for an admin session's mac_app
    /// (VisorServer+AdminApps); nil where this server can't reach them.
    @ObservationIgnored public var computerApps: (any ComputerApps)?
    /// Those being reopened now, by name: one at a time each.
    @ObservationIgnored var reopeningApps: Set<String> = []
    /// Every idle agent is being restarted, one after another (restart_agent's
    /// `all_idle`), and how long each may take to run again (tests set it).
    @ObservationIgnored var restartingAllIdle = false
    static var adminRestartWait: TimeInterval = 90
    static var adminRestartLook: Duration = .milliseconds(500)
    /// How long an app asked to quit, then one opened, is waited for (in
    /// seconds), and how often it's looked at.
    static var appQuitWait: TimeInterval = 60
    static var appOpenWait: TimeInterval = 20
    static var appLook: Duration = .milliseconds(500)
    @ObservationIgnored public var containerGitIdentity: (@Sendable (PlacedContainer) async -> ContainerGitIdentity?)? {
        didSet { if let containerGitIdentity { containerGitIdentityGiven(containerGitIdentity) } }
    }
    /// Whether `containerGitIdentity` is to come: said before the server
    /// starts where agent-proxy is folded into it (MacServer.run), so the
    /// agents carried on at its start wait for it, within
    /// `containerGitIdentityWait`.
    @ObservationIgnored public var containerGitIdentityExpected = false
    /// How long an agent's start waits for its git identity: agent-proxy's
    /// fold-in and its answer together. A test's is shorter.
    @ObservationIgnored package var containerGitIdentityWait: Duration = .seconds(10)
    /// The agents' starts waiting for `containerGitIdentity` to be set, by
    /// a key of each's own (VisorServer+ContainerGitIdentity).
    @ObservationIgnored var containerGitIdentityWaiters: [UUID: ContainerGitIdentityWaiter] = [:]
    /// The agents Visor starts itself in its Sessions container, for the
    /// sessions placed there (VisorServer+ContainerRunner): the driver
    /// asks it of their tokens.
    @ObservationIgnored package lazy var containerRunner = ContainerRunner(tokens: agentTokens) { [weak self] id in
        self?.session(id).map { !$0.info.archived }
    }
    /// The wrappers of the native sessions whose agents dial in
    /// (VisorServer+NativeDialIn): the
    /// driver asks it of their tokens.
    @ObservationIgnored package lazy var nativeWrappers = NativeWrappers(tokens: agentTokens) { [weak self] id in
        self?.session(id).map { !$0.info.archived }
    }

    /// The sessions' store, written once `archiveSaveDelay` after a change
    /// however many come in it (saveArchive): written whole on each, when
    /// it was sessions.json, it was most of the gigabytes a day the Mac saw
    /// Visor write.
    var archiveSavePending = false
    /// How long a change waits to be written with those after it.
    var archiveSaveDelay: Duration = .seconds(30)

    /// The agents have been ended for a quit: nothing is left to wait for.
    public internal(set) var agentsEnded = false
    /// This process is ending, and its containers are being stopped for it.
    var leavingContainers = false
    /// The end under way (VisorServer+Lifecycle, `endOnce`).
    var ending: Task<Void, Never>?
    /// A quit or a relaunch was asked for: this process ends by itself then,
    /// with 0, whatever else asks for its end meanwhile (a TERM).
    public internal(set) var endAsked = false
}

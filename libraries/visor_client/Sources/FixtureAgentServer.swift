import Foundation
import VisorProtocol
import VisorServices

/// Answers as a server would, from the fixtures, at once. The transcript's
/// sync, once it has the rows, is held for as long as it is asked, as a
/// server holds it while nothing changes. Anything that would change
/// something is taken, and nothing changes. What it answers with goes
/// through the wire's own coding first (`wire`), as a server's answer
/// does: a screenshot of the fixture is then a run of the decoders too, on
/// whatever platform it is taken. (Two settings are kept, for their
/// switches: a session's notifications, and its pin.)
final class FixtureAgentServer: AgentServer {
    private var onEvent: (@MainActor (AgentServerEvent) -> Void)?

    func authenticate(_ record: AgentServerRecord) async throws -> String? { VisorFixture.record.name }

    /// An envelope as it arrives: encoded and decoded again.
    static func wire(_ envelope: Envelope) -> Envelope {
        Envelope.decode(envelope.encoded()) ?? envelope
    }

    /// The fixture's sessions and catalogs, as a `welcome` carries them.
    static var welcome: Envelope {
        wire(Envelope.welcome(host: VisorFixture.record.name, sessions: VisorFixture.sessions, catalogs: VisorFixture.catalogs))
    }

    func openChannel(onEvent: @escaping @MainActor (AgentServerEvent) -> Void) {
        self.onEvent = onEvent
        let welcome = Self.welcome
        // As a server of this build lists them (its notifications' kinds).
        let sessions = kept(welcome.sessions ?? [])
        Task {
            onEvent(.welcome(name: welcome.host ?? "", sessions: sessions, catalogs: welcome.catalogs ?? []))
        }
    }

    func closeChannel() { onEvent = nil }

    func delay(milliseconds: Int32) async {
        try? await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
    }

    func unsubscribe(_ session: String) {}

    /// The sign-in-code screen's sign-in has had its code: it waits no more.
    private var signedIn = false

    /// A sign-in's code, taken as a server takes it: the sign-in ends, and
    /// the session is told so — here with the code it was given, so a test
    /// sees what reached the sign-in, and by which way (a message for the
    /// agent goes nowhere in the fixture).
    func signIn(_ session: String, code: String) {
        guard let onEvent else { return }
        signedIn = true
        let reply = Self.wire(.ephemeral(session: session, turn: .idle, status: [], activity: nil, busy: false,
                                         approval: nil, queued: [], notice: "Signed in to Claude again with the code \(code).",
                                         signIn: nil))
        Task { onEvent(.session(reply)) }
    }

    /// The turn screen's turn has begun its steps, and has ended.
    private var turnStarted = false
    private var turnEnded = false
    /// Where its turn stands: what a subscribe's state gives, as a
    /// server's does.
    private var turnNow = VisorFixture.turnSteps[0]

    func subscribe(_ session: String) {
        guard let onEvent else { return }
        if session == VisorFixture.chatSession, VisorFixture.screen == "turn" { return walkTurn(onEvent) }
        if session == VisorFixture.chatSession, let still = VisorFixture.stillTurn {
            let busy = still.waits.first?.kind != .background
            let reply = Self.wire(.ephemeral(session: session, turn: still, status: [], activity: nil, busy: busy,
                                             approval: nil, queued: [], notice: nil, signIn: nil))
            Task { onEvent(.session(reply)) }
            return
        }
        // The chat waits on a tool call; on the question screen, on a
        // question; on the sign-in-code screen, on Claude's sign-in.
        let signingIn = session == VisorFixture.chatSession && VisorFixture.screen == "sign-in-code" && !signedIn
        let approval: ApprovalRequest? = session != VisorFixture.chatSession || signingIn ? nil
            : VisorFixture.screen == "question" ? VisorFixture.question
            : ApprovalRequest(id: "fixture-approval", tool: "Bash", summary: "swift test --filter SyncTests")
        let turn = TurnState.of(approval: approval, signIn: signingIn, busy: false, sending: false, responding: false, status: [], background: [])
        let reply = Self.wire(.ephemeral(session: session, turn: turn, status: [], activity: nil, busy: false,
                                         approval: approval, queued: [], notice: nil,
                                         signIn: signingIn ? VisorFixture.signInPage : nil))
        Task {
            // The question opens a sheet as it comes: not while the window turns.
            if approval?.questions != nil { await VisorFixture.standing() }
            onEvent(.session(reply))
        }
    }

    /// The turn screen's chat: a turn going through its states, as a
    /// server tells them (`ephemeral` on subscribing, then `turn` as each
    /// comes), then its end; its reply's row comes with the sync a moment
    /// after (`transcript(of:)`). No words of the reply come before it.
    private func walkTurn(_ onEvent: @escaping @MainActor (AgentServerEvent) -> Void) {
        let session = VisorFixture.chatSession
        let snapshot = Self.wire(.ephemeral(session: session, turn: turnNow, status: [], activity: nil, busy: !turnEnded,
                                            approval: nil, queued: [], notice: nil, signIn: nil))
        Task { onEvent(.session(snapshot)) }
        guard !turnStarted else { return }
        turnStarted = true
        Task {
            for step in VisorFixture.turnSteps.dropFirst() {
                try? await Task.sleep(nanoseconds: VisorFixture.turnStep)
                turnNow = step
                onEvent(.session(Self.wire(.turn(session: session, step))))
            }
            try? await Task.sleep(nanoseconds: VisorFixture.turnStep)
            turnNow = .idle
            turnEnded = true
            onEvent(.session(Self.wire(.busy(session: session, false))))
            onEvent(.session(Self.wire(.turn(session: session, .idle))))
        }
    }

    func acknowledge(_ session: String) {}
    /// On the `earlier` screen, the goal session's thread goes back further:
    /// a page of 200 rows comes half a second after it is asked for, as
    /// from a server, and there is nothing before those.
    func loadEarlier(_ session: String, before: String) {
        if let onEvent, VisorFixture.screen == "calls", session == VisorFixture.goalSession {
            Task {
                try? await Task.sleep(for: .milliseconds(50))
                onEvent(.session(Self.wire(VisorFixture.calls(before: before, session: session))))
            }
            return
        }
        guard let onEvent, VisorFixture.screen == "earlier", session == VisorFixture.goalSession else { return }
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            var page = Envelope(type: "earlier")
            page.session = session
            page.entries = (0..<200).map { index in
                TranscriptEntry(id: "\(session)-earlier-\(index)", role: index % 2 == 0 ? .user : .assistant, text: "Earlier row \(index)")
            }
            page.more = false
            onEvent(.session(Self.wire(page)))
        }
    }

    /// The sessions whose notifications were switched off here: the one
    /// setting the fixture keeps, as a server keeps it, so its switch in
    /// Session details stays where it was put.
    private var muted: Set<String> = []
    /// The kinds of notification switched off, by session.
    private var kindsOff: [String: Set<String>] = [:]
    /// The sessions pinned here, and those unpinned here: kept, as a
    /// server keeps them, so a pin or an unpin stays (the fixture's own
    /// pins until then).
    private var pinned: Set<String> = []
    private var unpinned: Set<String> = []
    /// It keeps pins, as a server of 0.73 or later does.
    var pins: Bool { true }
    /// Where the sessions moved here are placed (Migrate…'s container and
    /// back).
    private var placed: [String: SessionPlacement] = [:]
    /// The sessions moved into the admin container here.
    private var inAdmin: Set<String> = []
    /// The working directories sessions were given here (Session details'
    /// Working Directory…).
    private var folders: [String: String] = [:]

    /// The fixture's sessions, with what was switched and moved here.
    private func kept(_ sessions: [SessionInfo]) -> [SessionInfo] {
        sessions.map { info in
            var info = info
            info.notifications = !muted.contains(info.id)
            info.notificationsOff = PushKind.allCases.map(\.rawValue).filter { kindsOff[info.id, default: []].contains($0) }
            if pinned.contains(info.id) { info.pinned = true } else if unpinned.contains(info.id) { info.pinned = false }
            if let place = placed[info.id] { info.placement = place }
            if inAdmin.contains(info.id) { info.adminContainer = true }
            if let folder = folders[info.id] { info.cwd = folder }
            return info
        }
    }

    /// The fixture's computer has a Sessions container, on, that takes
    /// sessions (so Migrate… and New Session offer it); on
    /// `new-session-no-container`, one turned off, which takes none. It's
    /// signed in to Claude by itself, with the old shared token still kept
    /// until it's removed.
    func sessionsContainer() async -> ContainerStatus? {
        VisorFixture.screen == "new-session-no-container"
            ? ContainerStatus(state: .off, enabled: false, canRun: true, cpus: 8, memoryGiB: 16, idleMinutes: 30,
                              claudeCredential: !claudeAccounts.isEmpty, claudeAccounts: claudeAccountStatuses, claudeFailover: claudeFailover)
            : ContainerStatus(state: .stopped, enabled: true, canRun: true, cpus: 8, memoryGiB: 16, idleMinutes: 30,
                              claudeCredential: !claudeAccounts.isEmpty, claudeAccounts: claudeAccountStatuses, claudeFailover: claudeFailover,
                              claudeSignedIn: true)
    }

    /// Its admin container, on, on `sessions-admin` alone: elsewhere it has
    /// none, as most computers.
    func adminContainer() async -> ContainerStatus? {
        VisorFixture.screen == "sessions-admin"
            ? ContainerStatus(state: .stopped, enabled: true, canRun: true, cpus: 4, memoryGiB: 8, idleMinutes: 30) : nil
    }

    /// The container's Claude accounts kept, by name (their tokens never
    /// kept here): the old shared one at first; the one preferred; failover.
    private var claudeAccounts: [String] = [ClaudeCredential.defaultName]
    private var claudeActive: String?
    private var claudeFailover = true

    /// The accounts as a server says, the active one (or the first) in use.
    private var claudeAccountStatuses: [ClaudeAccountStatus] {
        let active = claudeActive.flatMap { claudeAccounts.contains($0) ? $0 : nil } ?? claudeAccounts.first
        return claudeAccounts.map { ClaudeAccountStatus(name: $0, active: $0 == active, inUse: $0 == active) }
    }

    /// Kept (or removed) as `default`, as a server before 0.73 keeps it.
    func setContainerClaudeCredential(_ token: String?) async throws -> ContainerStatus {
        try await setContainerClaudeAccount(ClaudeCredential.defaultName, token: token)
    }

    /// Kept (or removed), as a server keeps it: refused, in the server's
    /// words, for a name that isn't one or a token that isn't a
    /// setup-token's; never kept or shown here.
    func setContainerClaudeAccount(_ name: String, token: String?) async throws -> ContainerStatus {
        guard ClaudeCredential.isAccountName(name) else { throw AgentServerError.message(ClaudeCredential.nameProblem) }
        if let token {
            if let problem = ClaudeCredential.problem(token) { throw AgentServerError.message(problem) }
            if !claudeAccounts.contains(name) { claudeAccounts.append(name) }
        } else {
            claudeAccounts.removeAll { $0 == name }
            if claudeActive == name { claudeActive = nil }
        }
        return await sessionsContainer() ?? ContainerStatus(state: .off)
    }

    /// The account preferred, and failover, as a server keeps them.
    func chooseContainerClaudeAccount(active: String?, failover: Bool?) async throws -> ContainerStatus {
        if let active {
            guard claudeAccounts.contains(active) else { throw AgentServerError.message("No Claude account is named \(active).") }
            claudeActive = active
        }
        if let failover { claudeFailover = failover }
        return await sessionsContainer() ?? ContainerStatus(state: .off)
    }

    /// The sessions New Session started in the container here.
    private var startedInContainer: [SessionInfo] = []

    /// New Session in the container, as a server answers once its agent
    /// has started there: a Claude Code session placed in it, in a folder
    /// of its own on Sessions (`VisorFixture.containerSession`). On
    /// `new-session-container-refused`, refused as a server refuses one
    /// whose container went without egress since it was last asked.
    func startSessionInContainer(agent: AgentKind, by route: AgentRoute?, title: String, model: String?, effort: String?, text: String?) async throws -> SessionInfo {
        if VisorFixture.screen == "new-session-container-refused" {
            throw AgentServerError.message(VisorFixture.containerRefusal)
        }
        let id = VisorFixture.containerSession
        var info = SessionInfo(id: id, agent: agent, cwd: VisorFixture.containerSessionsFolder + (agent == .codex ? "/Codex/" : "/Claude/") + id,
                               title: title.isEmpty ? "\(route?.title(of: agent) ?? agent.title) (container)" : title, skipPermissions: true,
                               model: model, effort: effort, created: VisorFixture.now)
        info.updated = VisorFixture.now
        info.placement = .container
        info.route = route
        startedInContainer.removeAll { $0.id == id }
        startedInContainer.append(info)
        return Self.wire(.sessions([info])).sessions?.first ?? info
    }

    func sessions() async throws -> [SessionInfo] { kept(listed) }

    /// The fixture's sessions, those restored and started in the
    /// container, and the chat carried on once it has been (Super
    /// Compact's cut-over).
    var listed: [SessionInfo] {
        let all = (Self.welcome.sessions ?? []) + restored + startedInContainer
        return cutOver ? VisorFixture.continued(all) : all
    }

    // Super Compact (FixtureAgentServer+SuperCompact): the chat's job, its
    // HANDOFF.md as edited, and whether it has been cut over.
    // The job is the screen's until the first call asks for it (`seeded`).
    var superCompactJob: SuperCompactStatus?
    var superCompactSeeded = false
    /// A job started here runs on to its end (the one the running screen
    /// opens on stays where it is, for its pictures).
    var superCompactFinishes = false
    var superCompactHandoff = VisorFixture.handoff
    var cutOver = false
    func startSession(id: String, agent: AgentKind, cwd: String, title: String, skipPermissions: Bool, resume: String?) async throws -> [SessionInfo] { [] }
    /// Given another folder as `act` gives it; one named blocked-memory moves
    /// with a warning, as a server's does when the project's memory can't
    /// be written there (the sheet then says what didn't come).
    func moveFolder(_ session: String, to path: String) async throws -> (sessions: [SessionInfo], warnings: [String]) {
        let sessions = try await act(.moveFolder(path: path), on: session)
        let folder = path.trimmingCharacters(in: .whitespaces)
        guard folder.hasSuffix("/blocked-memory") else { return (sessions, []) }
        return (sessions, ["The memory file notes.md wasn't copied to \(folder)'s project: permission denied"])
    }

    func act(_ action: SessionAction, on session: String) async throws -> [SessionInfo] {
        // Moved into the container or back, as a server answers: the
        // session, placed there (kept, as the screens move on).
        if action == .moveToContainer || action == .moveBack {
            placed[session] = action == .moveToContainer ? .container : .host
            return kept(listed).filter { $0.id == session }.map { Self.wire(.sessions([$0])).sessions?.first ?? $0 }
        }
        // Into the admin container for some hours or for good, and out.
        var intoAdmin = false
        if case .moveIntoAdmin = action { intoAdmin = true }
        if intoAdmin || action == .moveOutOfAdmin {
            placed[session] = intoAdmin ? .container : .host
            if intoAdmin { inAdmin.insert(session) } else { inAdmin.remove(session) }
            return kept(listed).filter { $0.id == session }.map { Self.wire(.sessions([$0])).sessions?.first ?? $0 }
        }
        // Given another folder, as a server answers: refused mid-turn, in a
        // container, and for a path not from the root or the folder it's
        // in, in the server's words; else the session, there.
        if case .moveFolder(let path) = action {
            let folder = path.trimmingCharacters(in: .whitespaces)
            guard let info = kept(listed).first(where: { $0.id == session }) else { throw AgentServerError.message("No such session.") }
            if (info.placement ?? .host) == .container {
                throw AgentServerError.message("“\(info.title)” runs from its own folder in the Sessions directory: a container session's folder doesn't change.")
            }
            if info.busy { throw AgentServerError.message("“\(info.title)” is working: wait for it to finish, then change its folder.") }
            guard folder.hasPrefix("/") else { throw AgentServerError.message("\(folder) is not a full path (one from /).") }
            guard folder != info.cwd else { throw AgentServerError.message("The session is in \(folder) already.") }
            folders[session] = folder
            return kept(listed).filter { $0.id == session }.map { Self.wire(.sessions([$0])).sessions?.first ?? $0 }
        }
        switch action {
        case .notifications(let on): if on { muted.remove(session) } else { muted.insert(session) }
        case .notificationKind(let kind, let on):
            if on { kindsOff[session, default: []].remove(kind.rawValue) } else { kindsOff[session, default: []].insert(kind.rawValue) }
        case .pin:
            unpinned.remove(session)
            pinned.insert(session)
        case .unpin:
            pinned.remove(session)
            unpinned.insert(session)
        default: return []
        }
        return kept(Self.welcome.sessions ?? []).filter { $0.id == session }.map { Self.wire(.sessions([$0])).sessions?.first ?? $0 }
    }
    func sendMessage(_ session: String, text: String, images: [String]) async throws -> [SessionInfo] { [] }

    func transcript(of session: String, since revision: Int, generation: Int, after: String?) async throws -> Envelope {
        if revision == 1, VisorFixture.screen == "learns-earlier", session == VisorFixture.chatSession {
            // The held sync answered ten seconds on with no row changed but
            // word of earlier rows, as a server's first answer after a
            // launch can (often the one to a send): the thread must not
            // move for it.
            try await Task.sleep(nanoseconds: 10_000_000_000)
            var e = Envelope.transcript(session: session, entries: [], streaming: "", activity: nil, busy: false, error: nil)
            e.revision = 2
            e.generation = 1
            e.more = true
            return Self.wire(e)
        }
        if VisorFixture.screen == "torrent", session == VisorFixture.chatSession, (1...40).contains(revision) {
            // A reply pouring in: four seconds after the chat opens, a row
            // every quarter second for ten seconds, each after the last.
            try await Task.sleep(nanoseconds: revision == 1 ? 4_000_000_000 : 250_000_000)
            let row = TranscriptEntry(id: "torrent-\(revision)", role: .assistant,
                                      text: "Row \(revision) of the reply: the sync queue drained another batch of offline rows, "
                                          + "checked each against the server's copy, and moved on to the next.")
            var e = Envelope.transcript(session: session, entries: [row], streaming: "", activity: nil, busy: false, error: nil)
            e.after = [revision == 1 ? VisorFixture.transcript.last?.id ?? "" : "torrent-\(revision - 1)"]
            e.revision = revision + 1
            e.generation = 1
            return Self.wire(e)
        }
        if VisorFixture.screen == "arrivals", session == VisorFixture.chatSession, revision == 1 || revision == 2 {
            // Rows come in as a reply would: two twelve seconds on, one
            // more fourteen seconds after, each after the last there was.
            // (The pill stays until tapped here: `newRowsPillSeconds`.)
            // With a `goFile`, the first two come a second after it does.
            let go = VisorFixture.goFile
            if revision == 1, !go.isEmpty {
                while !FileManager.default.fileExists(atPath: go) { try await Task.sleep(nanoseconds: 250_000_000) }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } else {
                try await Task.sleep(nanoseconds: revision == 1 ? 12_000_000_000 : 14_000_000_000)
            }
            let rows = revision == 1
                ? [TranscriptEntry(id: "arrival-1", role: .user, text: "Run them now, please."),
                   TranscriptEntry(id: "arrival-2", role: .assistant, text: "Running the sync tests now.")]
                : [TranscriptEntry(id: "arrival-3", role: .assistant, text: "All 42 sync tests pass, offline rows included.")]
            var e = Envelope.transcript(session: session, entries: rows, streaming: "", activity: nil, busy: false, error: nil)
            e.after = revision == 1 ? [VisorFixture.transcript.last?.id ?? "", "arrival-1"] : ["arrival-2"]
            e.revision = revision + 1
            e.generation = 1
            return Self.wire(e)
        }
        if VisorFixture.screen == "turn", session == VisorFixture.chatSession, revision == 1 {
            // The reply's row, once the turn has ended, and a moment
            // longer, as the record catches up.
            while !turnEnded { try await Task.sleep(nanoseconds: 100_000_000) }
            try await Task.sleep(nanoseconds: 1_000_000_000)
            var e = Envelope.transcript(session: session, entries: [VisorFixture.turnReply],
                                        streaming: "", activity: nil, busy: false, error: nil)
            e.after = [VisorFixture.transcript.last?.id ?? ""]
            e.revision = 2
            e.generation = 1
            return Self.wire(e)
        }
        if VisorFixture.screen == "burst", session == VisorFixture.chatSession, revision == 1 {
            // A burst of long rows at once, as a reply that ran on while
            // the app was away comes in when it is back: more than a
            // screen of them, taller than the list guesses before it has
            // measured them.
            try await Task.sleep(nanoseconds: 8_000_000_000)
            let paragraph = "The retry queue now keeps each row's last edit, so a row changed twice while offline reaches the server once, as it was last written, and the banner says how many are still waiting."
            let rows = (1...8).map { n in
                TranscriptEntry(id: "burst-\(n)", role: .assistant,
                                text: n == 8 ? "Burst done: every row is on the server."
                                    : "Step \(n).\n\n\(paragraph)\n\n```swift\nfunc retry(_ row: Row) async throws {\n    try await server.save(row)\n    store.markSent(row.id)\n}\n```\n\n\(paragraph)")
            }
            var e = Envelope.transcript(session: session, entries: rows, streaming: "", activity: nil, busy: false, error: nil)
            e.after = [VisorFixture.transcript.last?.id ?? ""] + (1..<8).map { "burst-\($0)" }
            e.revision = 2
            e.generation = 1
            return Self.wire(e)
        }
        if revision >= 1 {
            // Up to date: held, as a server holds it, until asked to stop.
            while !Task.isCancelled { try await Task.sleep(nanoseconds: 60_000_000_000) }
            throw CancellationError()
        }
        if VisorFixture.screen == "calls", session == VisorFixture.goalSession {
            var e = VisorFixture.calls(before: nil, session: session)
            (e.type, e.streaming, e.busy) = ("transcript", "", false)
            (e.revision, e.generation, e.reset) = (1, 1, true)
            return Self.wire(e)
        }
        let rows = session == VisorFixture.chatSession ? VisorFixture.transcript
            : session == VisorFixture.continuedSession ? VisorFixture.continuedTranscript
            : [TranscriptEntry(id: session + "-1", role: .user, text: "Start on this."),
               TranscriptEntry(id: session + "-2", role: .assistant, text: VisorFixture.sessions.first { $0.id == session }?.preview ?? "")]
        var e = Envelope.transcript(session: session, entries: rows, streaming: "", activity: nil, busy: false, error: nil)
        e.revision = 1
        e.generation = 1
        e.reset = true
        e.more = VisorFixture.screen == "earlier" && session == VisorFixture.goalSession
        return Self.wire(e)
    }

    func commands(for session: String) async throws -> [SlashCommand] {
        [SlashCommand(name: "compact", description: "Summarize the conversation so far"),
         SlashCommand(name: "goal", description: "Keep working until a condition is met")]
    }

    func resumable(agent: AgentKind, cwd: String) async throws -> [ResumableSession] { [] }
    func relocateSessions(from cwd: String, to destination: String) async throws -> [SessionInfo] { [] }

    func folders(at path: String) async throws -> FolderListing { FolderListing(path: path, folders: []) }
    func makeFolder(_ path: String) async throws -> String { path }
    func fileData(path: String) async throws -> String { VisorFixture.picture }
    func upload(base64: String, name: String) async throws -> String { VisorFixture.picturePath }

    func search(_ query: String) async throws -> [SearchHit] {
        [SearchHit(session: VisorFixture.chatSession, message: "f9", role: "assistant", snippet: "Rows now sync in the background…",
                   title: "Offline sync", cwd: "/Users/visor/Developer/weather")]
    }

    // MARK: Session archives

    /// The sessions restored here from VisorFixture.backups, listed from
    /// then on as a server lists a session it started again.
    private var restored: [SessionInfo] = []

    var archives: Bool { true }

    func backups() async throws -> [SessionBackup] { VisorFixture.backups.map { SessionBackup(json: $0.json) ?? $0 } }

    /// A session of one of VisorFixture.backups put back as a server puts
    /// it back: refused while it is here when imported, else restored.
    func restore(_ path: String, sessions ids: [String]?) async throws -> (backup: SessionBackup, sessions: [SessionInfo]) {
        guard var backup = VisorFixture.backups.first(where: { $0.path == path }) else { throw AgentServerError.message("No such backup") }
        let here = Set(((Self.welcome.sessions ?? []) + restored).map(\.id))
        backup.sessions = backup.sessions.filter { ids?.contains($0.id) ?? true }.map { item in
            var item = item
            if here.contains(item.id) {
                item.outcome = backup.imported ? "Not restored: “\(item.title)” (\(item.id)) is on this computer already. Remove it first, then restore it."
                    : "Here already: left as it is."
            } else {
                item.outcome = "Restored."
                restored.append(SessionInfo(id: item.id, agent: .claude, cwd: VisorFixture.restoredFolder, title: item.title, created: VisorFixture.now))
            }
            return item
        }
        return (backup, kept((Self.welcome.sessions ?? []) + restored))
    }

    /// An export: the session's name and a small archive's bytes.
    func exportSession(_ session: String) async throws -> (token: String, file: MigrationFile) {
        let title = VisorFixture.sessions.first { $0.id == session }?.title ?? "Session"
        return (session, MigrationFile(id: "archive", place: "\(title)-2026-11-20.visorsession", size: VisorFixture.archive.count, packed: true))
    }

    func migrationRead(_ offer: String, file: String, offset: Int, length: Int) async throws -> (data: String, next: Int) {
        let bytes = VisorFixture.archive
        let end = min(bytes.count, offset + length)
        return (bytes[min(offset, end)..<end].base64EncodedString(), end)
    }

    /// An import: taken, and kept as VisorFixture's imported backup.
    func importUpload(size: Int, name: String) async throws -> String { "fixture-import" }
    func importWrite(_ token: String, offset: Int, data: String) async throws -> Int { offset + (Data(base64Encoded: data)?.count ?? 0) }
    func importFinish(_ token: String) async throws -> SessionBackup { VisorFixture.backups[0] }
}

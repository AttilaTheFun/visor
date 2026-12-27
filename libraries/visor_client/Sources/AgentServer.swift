// An agent server is somewhere agents run and a client manages them: a
// computer running Visor Server, reached at whatever address it has, is
// the one shipped; a company's service hosting remote agents is one a
// fork adds. Everything the client asks of a server goes through this
// protocol — signing in, the live channel, and each one-shot operation —
// so a different server is a different conformance, and nothing above it
// changes. The one shipped speaks the wire protocol (docs/protocol.md); a
// fork's speaks whatever its service speaks, and hands back the same
// values.

import VisorProtocol
import VisorServices

@MainActor
public protocol AgentServer: AnyObject {
    // MARK: Signing in and the live channel

    /// Signs in with the record's credentials, before the channel opens:
    /// the server's own name, if it gives one. Throws
    /// `AgentServerError.needsAuthentication` when the credentials are
    /// missing or refused, which the connection shows and does not retry.
    func authenticate(_ record: AgentServerRecord) async throws -> String?
    /// Whether the server signs in by several paths at once
    /// (`authenticate(_:byFirstOf:headStarts:timeouts:)`). One that does not
    /// is signed in by one path at a time, the next tried when one fails.
    var racesPaths: Bool { get }
    /// Signs in by whichever of `paths` answers first (the record's
    /// address aside): the first tried at once, each next one when the
    /// one before has had its `headStarts` entry alone, or at once when
    /// every one before it has failed, each given its `timeouts` entry. The server's name and the
    /// path that answered. `needsAuthentication` only when no path got in
    /// and one was refused for want of credentials.
    func authenticate(_ record: AgentServerRecord, byFirstOf paths: [String], headStarts: [Int32],
                      timeouts: [Int32]) async throws -> (name: String?, path: String)
    /// Opens the live channel after a sign-in. What the server says comes
    /// back through `onEvent`, starting with `.welcome`; `.closed` ends it
    /// (the connection reopens it after a while).
    func openChannel(onEvent: @escaping @MainActor (AgentServerEvent) -> Void)
    func closeChannel()
    /// Asks the open channel whether it is still there, now rather than
    /// at its next heartbeat: false when it does not answer in a moment.
    /// Asked when the app comes back to the front, where a channel that
    /// looks open may have died while the app was not running.
    func verifyChannel() async -> Bool
    /// A pause, for the reconnect backoff: the host's timer, which is
    /// portable where `Task.sleep` is not.
    func delay(milliseconds: Int32) async

    // MARK: Over the live channel

    /// Follows a session: its state and new rows arrive as `.session` events.
    func subscribe(_ session: String)
    /// Stops following a session that was left.
    func unsubscribe(_ session: String)
    /// The code a sign-in page showed, for the session's sign-in (`/login`).
    func signIn(_ session: String, code: String)
    /// The user has read what the session had to tell them.
    func acknowledge(_ session: String)
    /// Asks for the rows before `before`.
    func loadEarlier(_ session: String, before: String)

    // MARK: Sessions

    /// The server's sessions now, asked for outright rather than heard
    /// over the channel: the connection asks every minute, as the backup
    /// for a channel that has gone quiet or cannot be opened.
    func sessions() async throws -> [SessionInfo]
    /// Starts a session with the id the client chose. The sessions the
    /// answer names are taken into the list.
    func startSession(id: String, agent: AgentKind, cwd: String, title: String, skipPermissions: Bool, resume: String?) async throws -> [SessionInfo]
    /// The same, its agent started by `route` (OpenRouter's Ori). Refused
    /// by a server that knows none, which offers none either.
    func startSession(id: String, agent: AgentKind, by route: AgentRoute, cwd: String, title: String, skipPermissions: Bool,
                      resume: String?) async throws -> [SessionInfo]
    /// One command on a session; the sessions the answer names are taken
    /// into the list (after `.end`, they replace it).
    func act(_ action: SessionAction, on session: String) async throws -> [SessionInfo]
    /// The session given another working folder, `path` on its computer:
    /// the sessions the answer names, and what couldn't be brought along
    /// once its conversation had moved (its memory, say), in the server's
    /// words. Empty when everything came.
    func moveFolder(_ session: String, to path: String) async throws -> (sessions: [SessionInfo], warnings: [String])
    /// A message from the user, with the paths of any pictures already
    /// uploaded. Sent to a working agent, it waits in the session's queue.
    func sendMessage(_ session: String, text: String, images: [String]) async throws -> [SessionInfo]
    /// The same, under the id of the row it was sent from: a server takes
    /// a send it has had under that id once, so it may be sent again when
    /// whether it arrived isn't known.
    func sendMessage(_ session: String, text: String, images: [String], id: String) async throws -> [SessionInfo]
    /// The session's rows past `revision` in `generation`, as a transcript
    /// envelope; the server holds the answer until the rows have moved
    /// (or for a while, then answers with the same). With `after`, a
    /// client catching up asks for the next page of those rows, the ones
    /// after that row (answered at once; `later` says more follow).
    func transcript(of session: String, since revision: Int, generation: Int, after: String?) async throws -> Envelope
    /// The slash commands the session's agent takes.
    func commands(for session: String) async throws -> [SlashCommand]
    /// The session's inbox and outbox, oldest first: what other sessions
    /// sent it and what it sent them. Empty from a server before 0.47.
    func mail(for session: String) async throws -> (inbox: [MailMessage], outbox: [MailMessage])
    /// One of the session's subagents' conversation, as rows.
    func subagentTranscript(of session: String, agent: String) async throws -> [TranscriptEntry]
    /// How an agent's account stands now: read afresh where the server
    /// can ask the agent, what it last heard where it cannot. Nil from a
    /// server that does not say.
    func account(of agent: AgentKind) async throws -> AgentAccount?
    /// The agent's own sessions started in `cwd`, newest first.
    func resumable(agent: AgentKind, cwd: String) async throws -> [ResumableSession]
    /// The sessions that ran in a folder follow it to where it moved.
    func relocateSessions(from cwd: String, to destination: String) async throws -> [SessionInfo]

    // MARK: New sessions, where the server sets them up its own way

    /// How a new session is set up here: in a folder (a computer's), or
    /// from the server's own choices, and whether only with its first
    /// message.
    var starting: SessionStarting { get }
    /// The named choices a new session starts from, when
    /// `starting.fromChoices`.
    func startChoices() async throws -> [StartChoice]
    /// Starts a session with its first message, for a server whose
    /// sessions start only with one (`starting.withFirstMessage`): the
    /// session started, whose id may be the server's own rather than
    /// `id`. By default, started and then sent the message.
    func startSession(id: String, agent: AgentKind, cwd: String, title: String, skipPermissions: Bool,
                      firstMessage: String) async throws -> SessionInfo
    /// Whether the server keeps its sessions' titles, archive and ending
    /// itself. One that does not has them kept on this device, by record
    /// (renaming, archiving and removing work the same to the user).
    var managesSessions: Bool { get }

    // MARK: Folders and files

    func folders(at path: String) async throws -> FolderListing
    /// Creates the folder (and its parents); where it landed.
    func makeFolder(_ path: String) async throws -> String
    /// The bytes of a picture the server holds, base64.
    func fileData(path: String) async throws -> String
    /// Puts a picture or a video on the server; where it landed, which is
    /// what the agent is then pointed at.
    func upload(base64: String, name: String) async throws -> String
    /// The messages whose words match, across every session, best first.
    func search(_ query: String) async throws -> [SearchHit]

    // MARK: Where the server has them

    /// Gives the server this device's push token, and the kinds of push it
    /// doesn't want (`PushKind`'s raw values). Whether the server sends
    /// pushes: then it says what happened, and the device does not say it
    /// too. A server without pushes answers false.
    func registerPush(token: String, platform: String, environment: String, topic: String, muted: [String]) async throws -> Bool
    /// The server's connection codes, as the server itself shows them: the
    /// one its QR code carries, and one leading with each kind of path, so
    /// a device that has the server can hand it on to another.
    func connectionCodes() async throws -> ConnectionCodes

    // MARK: The relay (RelayCourier)

    /// Whether the server takes part in the relay: its agents message
    /// sessions on the other servers this device is connected to, the
    /// messages carried by this device.
    var relays: Bool { get }
    /// Tells the server what this device is connected to: the messages
    /// its agents wrote for sessions on those servers come back, for this
    /// device to carry.
    func relay(_ report: DirectoryReport) async throws -> [RelayMessage]
    /// A message carried here from another server: what became of it.
    /// The same message carried again is answered the same, not taken
    /// twice.
    func deliver(_ message: RelayMessage) async throws -> RelayReceipt
    /// What became of a message from this server, where it went.
    func confirm(_ receipt: RelayReceipt) async throws

    // MARK: Moving a session to another server (SessionMigration)

    /// Whether sessions move to and from this server.
    var migrates: Bool { get }
    /// A session offered for moving elsewhere: its agent's files for its
    /// conversation. Its route is said with it, so a server knows that
    /// this device carries it on.
    func migrationOffer(for session: SessionInfo) async throws -> MigrationOffer
    /// Up to `length` bytes of one of an offer's files from `offset`,
    /// base64, and where the next piece starts.
    func migrationRead(_ offer: String, file: String, offset: Int, length: Int) async throws -> (data: String, next: Int)
    /// What this server will do with a session offered by another.
    func migrationPlan(for offer: MigrationOffer) async throws -> MigrationPlan
    /// A piece of a file carried here for a move, at `offset`.
    func migrationWrite(_ plan: String, file: String, offset: Int, data: String) async throws
    /// Ends a move here, the session started in the plan's new folder: the
    /// new session's id, and the server's sessions.
    func migrationFinish(_ plan: String) async throws -> (session: String, sessions: [SessionInfo])

    // MARK: Backing sessions up (`/api/backups`)

    /// Whether this server backs its sessions up to a folder and restores
    /// them from one.
    var backsUp: Bool { get }
    /// Backs up the sessions named (every one not archived, when nil): the
    /// backup, with what became of each session.
    func backUp(sessions: [String]?) async throws -> SessionBackup
    /// The backups kept on the server's computer, newest first.
    func backups() async throws -> [SessionBackup]
    /// Puts back the sessions of the backup at `path` (those named, or
    /// all): what became of each, and the server's sessions.
    func restore(_ path: String, sessions: [String]?) async throws -> (backup: SessionBackup, sessions: [SessionInfo])

    // MARK: Session archives (`/api/sessions/<id>/export`, `/api/import`)

    /// Whether this server exports sessions as session archives, imports
    /// them, and restores one session of a backup by itself.
    var archives: Bool { get }

    /// The session as a session archive, kept on the server for reading a
    /// piece at a time (migrationRead, the file `archive`): the token to
    /// read it with, and its name and size (`place`, `size`).
    func exportSession(_ session: String) async throws -> (token: String, file: MigrationFile)
    /// An upload begun of a session archive of `size` bytes called `name`:
    /// the token its pieces are written with.
    func importUpload(size: Int, name: String) async throws -> String
    /// A piece of the upload at `offset`, base64: where the next starts.
    func importWrite(_ token: String, offset: Int, data: String) async throws -> Int
    /// The upload imported into the server's backups store: the backup it
    /// is kept as.
    func importFinish(_ token: String) async throws -> SessionBackup

    // MARK: Admin sessions (`/api/admin-sessions`)

    /// The sessions in the admin container, then the latest moved out, and
    /// the trail's latest steps; the server's refusal thrown (`unsupported`
    /// from a server before 0.80).
    func adminSessions() async throws -> AdminSessions
    /// How its admin container stands: nil from a server that has none, or
    /// doesn't say (before 0.79).
    func adminContainer() async -> ContainerStatus?

    // MARK: The Sessions container (`/api/container`)

    /// How its Sessions container stands: nil from a server that has none,
    /// or doesn't say (before 0.64). What Migrate… offers it by.
    func sessionsContainer() async -> ContainerStatus?
    /// A new Claude Code session in the Sessions container, its agent
    /// started there in a folder of its own, with `text` its first message
    /// if one is given: the session, once its agent has started; else the
    /// server's refusal, in its words (the container off, not ready).
    func startSessionInContainer(agent: AgentKind, by route: AgentRoute?, title: String, model: String?, effort: String?, text: String?) async throws -> SessionInfo
    /// The Claude credential of the container's agents (a `claude
    /// setup-token` token) kept as agent-proxy's, or removed with nil: how
    /// the container stands after; the server's refusal, in its words, when
    /// it isn't a setup-token's.
    func setContainerClaudeCredential(_ token: String?) async throws -> ContainerStatus
    /// The Claude account `name` kept with `token` (a `claude setup-token`
    /// token), or removed with nil: how the container stands after; the
    /// server's refusal, in its words (0.73 and later).
    func setContainerClaudeAccount(_ name: String, token: String?) async throws -> ContainerStatus
    /// The account preferred (`active`: one kept) and whether agent-proxy
    /// goes on with the next at a limit, each left as it is when nil.
    func chooseContainerClaudeAccount(active: String?, failover: Bool?) async throws -> ContainerStatus

    // MARK: Super Compact (`/api/sessions/<id>/super-compact`)

    /// Whether this server condenses a session's conversation into
    /// HANDOFF.md and carries the session on from it (docs/super-compact.md).
    var superCompacts: Bool { get }
    /// The session's job running, else its latest; nil when it has had none.
    func superCompact(of session: String) async throws -> SuperCompactStatus?
    /// Starts a job on the session (or carries its failed one on).
    func startSuperCompact(_ session: String) async throws -> SuperCompactStatus
    /// Cancels the session's running job, or discards a handoff that is
    /// done and waiting for its review.
    func cancelSuperCompact(_ session: String) async throws -> SuperCompactStatus
    /// HANDOFF.md of the session's job that is done.
    func superCompactHandoff(of session: String) async throws -> String
    /// The person's edits saved as HANDOFF.md: the job, its check run on them.
    func saveSuperCompactHandoff(of session: String, text: String) async throws -> SuperCompactStatus
    /// The cut-over: the new session started from HANDOFF.md, the old one
    /// archived. The new session's id, and the server's sessions.
    func superCompactCutover(_ session: String) async throws -> (session: String, sessions: [SessionInfo])

    // MARK: Pins

    /// Whether this server keeps its sessions' pins (`SessionInfo.pinned`,
    /// `act`'s `pin` and `unpin`): what Pin is offered by.
    var pins: Bool { get }

    // MARK: Identity and SSH

    /// What the server said of itself at the last sign-in: its id and
    /// its own addresses. Nil before a sign-in, and for a server that
    /// says nothing of the kind.
    var identity: ServerIdentity? { get }
    /// Puts this device's SSH public key among the server's user's
    /// authorized keys, so this device comes in over SSH from now on.
    func authorizeSSHKey(_ line: String) async throws
    /// "Forget this device": its SSH public key taken out of the server's
    /// user's authorized keys, where Visor put it.
    func forgetSSHKey(_ line: String) async throws
}

public extension AgentServer {
    /// A server that says nothing but the sessions: no warnings.
    func moveFolder(_ session: String, to path: String) async throws -> (sessions: [SessionInfo], warnings: [String]) {
        (try await act(.moveFolder(path: path), on: session), [])
    }

    /// Every Claude account agent-proxy keeps for the container removed (the
    /// old shared token, from before the container signed in by itself), as
    /// `status` names them (a server before 0.73: its single credential):
    /// how the container stands after.
    func removeContainerClaudeAccounts(_ status: ContainerStatus) async throws -> ContainerStatus {
        guard let accounts = status.claudeAccounts else { return try await setContainerClaudeCredential(nil) }
        var after = status
        for account in accounts { after = try await setContainerClaudeAccount(account.name, token: nil) }
        return after
    }

    func sendMessage(_ session: String, text: String, images: [String], id: String) async throws -> [SessionInfo] {
        try await sendMessage(session, text: text, images: images)
    }
    var racesPaths: Bool { false }
    func authenticate(_ record: AgentServerRecord, byFirstOf paths: [String], headStarts: [Int32],
                      timeouts: [Int32]) async throws -> (name: String?, path: String) {
        var record = record
        record.address = paths.first ?? record.address
        return (try await authenticate(record), record.address)
    }
    var starting: SessionStarting { .inFolders }

    func startSession(id: String, agent: AgentKind, by route: AgentRoute, cwd: String, title: String, skipPermissions: Bool,
                      resume: String?) async throws -> [SessionInfo] {
        throw AgentServerError.message("This server can't start \(route.title(of: agent)).")
    }

    func startChoices() async throws -> [StartChoice] { [] }
    func startSession(id: String, agent: AgentKind, cwd: String, title: String, skipPermissions: Bool,
                      firstMessage: String) async throws -> SessionInfo {
        let started = try await startSession(id: id, agent: agent, cwd: cwd, title: title, skipPermissions: skipPermissions, resume: nil)
        let sent = try await sendMessage(id, text: firstMessage, images: [])
        return (sent + started).first { $0.id == id }
            ?? SessionInfo(id: id, agent: agent, cwd: cwd, title: title, skipPermissions: skipPermissions, created: 0)
    }
    var managesSessions: Bool { true }
    func subagentTranscript(of session: String, agent: String) async throws -> [TranscriptEntry] { [] }
    func mail(for session: String) async throws -> (inbox: [MailMessage], outbox: [MailMessage]) { ([], []) }
    func account(of agent: AgentKind) async throws -> AgentAccount? { nil }
    func verifyChannel() async -> Bool { true }
    func registerPush(token: String, platform: String, environment: String, topic: String, muted: [String]) async throws -> Bool { false }
    func connectionCodes() async throws -> ConnectionCodes { throw AgentServerError.unsupported }
    var relays: Bool { false }
    func relay(_ report: DirectoryReport) async throws -> [RelayMessage] { throw AgentServerError.unsupported }
    func deliver(_ message: RelayMessage) async throws -> RelayReceipt { throw AgentServerError.unsupported }
    func confirm(_ receipt: RelayReceipt) async throws { throw AgentServerError.unsupported }
    var migrates: Bool { false }
    func migrationOffer(for session: SessionInfo) async throws -> MigrationOffer { throw AgentServerError.unsupported }
    func migrationRead(_ offer: String, file: String, offset: Int, length: Int) async throws -> (data: String, next: Int) {
        throw AgentServerError.unsupported
    }
    func migrationPlan(for offer: MigrationOffer) async throws -> MigrationPlan { throw AgentServerError.unsupported }
    func migrationWrite(_ plan: String, file: String, offset: Int, data: String) async throws { throw AgentServerError.unsupported }
    func migrationFinish(_ plan: String) async throws -> (session: String, sessions: [SessionInfo]) {
        throw AgentServerError.unsupported
    }
    var backsUp: Bool { false }
    func backUp(sessions: [String]?) async throws -> SessionBackup { throw AgentServerError.unsupported }
    func backups() async throws -> [SessionBackup] { throw AgentServerError.unsupported }
    func restore(_ path: String, sessions: [String]?) async throws -> (backup: SessionBackup, sessions: [SessionInfo]) {
        throw AgentServerError.unsupported
    }
    var archives: Bool { false }
    func exportSession(_ session: String) async throws -> (token: String, file: MigrationFile) { throw AgentServerError.unsupported }
    func importUpload(size: Int, name: String) async throws -> String { throw AgentServerError.unsupported }
    func importWrite(_ token: String, offset: Int, data: String) async throws -> Int { throw AgentServerError.unsupported }
    func importFinish(_ token: String) async throws -> SessionBackup { throw AgentServerError.unsupported }
    func sessionsContainer() async -> ContainerStatus? { nil }
    func adminSessions() async throws -> AdminSessions { throw AgentServerError.unsupported }
    func adminContainer() async -> ContainerStatus? { nil }
    func startSessionInContainer(agent: AgentKind, by route: AgentRoute?, title: String, model: String?, effort: String?, text: String?) async throws -> SessionInfo {
        throw AgentServerError.unsupported
    }
    func setContainerClaudeCredential(_ token: String?) async throws -> ContainerStatus { throw AgentServerError.unsupported }
    func setContainerClaudeAccount(_ name: String, token: String?) async throws -> ContainerStatus { throw AgentServerError.unsupported }
    func chooseContainerClaudeAccount(active: String?, failover: Bool?) async throws -> ContainerStatus { throw AgentServerError.unsupported }
    var superCompacts: Bool { false }
    func superCompact(of session: String) async throws -> SuperCompactStatus? { throw AgentServerError.unsupported }
    func startSuperCompact(_ session: String) async throws -> SuperCompactStatus { throw AgentServerError.unsupported }
    func cancelSuperCompact(_ session: String) async throws -> SuperCompactStatus { throw AgentServerError.unsupported }
    func superCompactHandoff(of session: String) async throws -> String { throw AgentServerError.unsupported }
    func saveSuperCompactHandoff(of session: String, text: String) async throws -> SuperCompactStatus { throw AgentServerError.unsupported }
    func superCompactCutover(_ session: String) async throws -> (session: String, sessions: [SessionInfo]) {
        throw AgentServerError.unsupported
    }
    var pins: Bool { false }
    var identity: ServerIdentity? { nil }
    func authorizeSSHKey(_ line: String) async throws { throw AgentServerError.unsupported }
    func forgetSSHKey(_ line: String) async throws { throw AgentServerError.unsupported }
}

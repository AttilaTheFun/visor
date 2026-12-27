// How a client gets into a server: its provider's sign-in first, then the
// live channel. A refusal is the server asking the user to sign in, shown
// as such and not retried. For a Mac the sign-in is `hello` over HTTP —
// let in on the network's word or the password, refused with 401
// otherwise — and the channel is the socket, logged in with the token
// hello gave; `SignInTests` covers that over scripted services.

import Foundation
@testable import VisorClient
import VisorProtocol
import VisorServices
import XCTest

/// A server that answers as the test scripts it.
final class ScriptedServer: AgentServer {
    /// What signing in answers: a name, or a failure.
    var signIn: Result<String?, Error> = .success("Scripted Mac")
    var channels = 0
    var subscribed: [String] = []
    var unsubscribed: [String] = []
    var codes: [String] = []
    var actions: [(SessionAction, String)] = []
    private var onEvent: (@MainActor (AgentServerEvent) -> Void)?

    /// A sign-in that never answers.
    var hangs = false
    private var hung: [CheckedContinuation<Void, Never>] = []

    /// The addresses signed in by, in order; those in `refused` fail.
    var signedInBy: [String] = []
    var refused: Set<String> = []
    var identity: ServerIdentity?
    /// Who answers at a path, where it is not `identity` (another computer
    /// at an address two share).
    var identityAt: [String: ServerIdentity] = [:]
    private var usual: ServerIdentity??

    func authenticate(_ record: AgentServerRecord) async throws -> String? {
        if hangs { await withCheckedContinuation { hung.append($0) } }
        signedInBy.append(record.address)
        if usual == nil { usual = .some(identity) }
        identity = identityAt[record.address] ?? usual ?? identity
        if refused.contains(record.address) { throw ScriptedFailure(status: 0) }
        return try signIn.get()
    }

    /// The relay, as a server would keep it: the reports it was given,
    /// the messages it has for the servers reported, what was carried to
    /// it (each taken once, by id), and the receipts brought back.
    var relays = true
    var reports: [DirectoryReport] = []
    var outbox: [RelayMessage] = []
    var taken: [String: RelayReceipt] = [:]
    var carriedHere: [RelayMessage] = []
    var receipts: [RelayReceipt] = []
    /// A server from before the relay: refuses every report.
    var refusesReports = false
    func relay(_ report: DirectoryReport) async throws -> [RelayMessage] {
        if refusesReports { throw ScriptedFailure(status: 404) }
        reports.append(report)
        let reached = Set(report.servers.map(\.id))
        return outbox.filter { reached.contains($0.to.server) && !receipts.map(\.message).contains($0.id) }
    }
    func deliver(_ message: RelayMessage) async throws -> RelayReceipt {
        carriedHere.append(message)
        if let receipt = taken[message.id] { return receipt }
        let receipt = RelayReceipt(message: message.id, outcome: .sent)
        taken[message.id] = receipt
        return receipt
    }
    func confirm(_ receipt: RelayReceipt) async throws { receipts.append(receipt) }
    /// A move: the offer it makes, and the plan it answers one with.
    var offer: MigrationOffer?
    var plan: MigrationPlan?
    func migrationOffer(for session: SessionInfo) async throws -> MigrationOffer { try XCTUnwrap(offer) }
    func migrationPlan(for offer: MigrationOffer) async throws -> MigrationPlan { try XCTUnwrap(plan) }
    /// The SSH keys handed over; `onAuthorize` is what the server does
    /// with one (a test lets the SSH address in from then on).
    var authorizedKeys: [String] = []
    var onAuthorize: (() -> Void)?
    func authorizeSSHKey(_ line: String) async throws { authorizedKeys.append(line); onAuthorize?() }

    func openChannel(onEvent: @escaping @MainActor (AgentServerEvent) -> Void) {
        channels += 1
        self.onEvent = onEvent
        let name = (try? signIn.get()) ?? nil
        Task { onEvent(.welcome(name: name ?? "", sessions: [], catalogs: [])) }
    }

    func closeChannel() {}

    /// The pauses asked for, each held until the test lets it go.
    private(set) var pauses: [Int32] = []
    private var held: [CheckedContinuation<Void, Never>] = []

    func delay(milliseconds: Int32) async {
        pauses.append(milliseconds)
        await withCheckedContinuation { held.append($0) }
    }

    /// Lets the oldest pause of this length end.
    func elapse(_ milliseconds: Int32) {
        guard let index = pauses.firstIndex(of: milliseconds) else { return }
        pauses.remove(at: index)
        held.remove(at: index).resume()
    }

    /// Ends the channel as the server would, or as a heartbeat would.
    func drop(_ reason: String) { onEvent?(.closed(reason)) }

    /// Says something over the channel, as the server would.
    func deliver(_ event: AgentServerEvent) { onEvent?(event) }

    /// Whether the open channel answers when asked outright.
    var alive = true
    var verified = 0
    func verifyChannel() async -> Bool { verified += 1; return alive }

    /// What asking for the sessions outright answers.
    var listed: Result<[SessionInfo], Error> = .success([])
    var asked = 0
    func sessions() async throws -> [SessionInfo] { asked += 1; return try listed.get() }

    func subscribe(_ session: String) { subscribed.append(session) }
    func unsubscribe(_ session: String) { unsubscribed.append(session) }
    func signIn(_ session: String, code: String) { codes.append(code) }
    func acknowledge(_ session: String) {}
    /// The rows asked for over the channel: the session, and the row they go before.
    var earlierAsked: [(session: String, before: String)] = []
    func loadEarlier(_ session: String, before: String) { earlierAsked.append((session, before)) }

    /// The sessions started, and the messages sent (session, text).
    var started: [(id: String, cwd: String)] = []
    var sent: [(String, String)] = []
    func startSession(id: String, agent: AgentKind, cwd: String, title: String, skipPermissions: Bool, resume: String?) async throws -> [SessionInfo] {
        started.append((id, cwd))
        return [SessionInfo(id: id, agent: agent, cwd: cwd, title: title, created: 0)]
    }
    func act(_ action: SessionAction, on session: String) async throws -> [SessionInfo] { actions.append((action, session)); return [] }
    /// What a send is answered with: the sessions as the server has them
    /// after it.
    var sendAnswer: [SessionInfo] = []
    /// What a send fails with, while it is set: the server never took it.
    var sendFailure: Error?
    func sendMessage(_ session: String, text: String, images: [String]) async throws -> [SessionInfo] {
        sent.append((session, text))
        if let sendFailure { throw sendFailure }
        return sendAnswer
    }
    /// The ids the sends came under, in order.
    var sentIDs: [String] = []
    func sendMessage(_ session: String, text: String, images: [String], id: String) async throws -> [SessionInfo] {
        sentIDs.append(id)
        return try await sendMessage(session, text: text, images: images)
    }

    /// How it sets up new sessions, its choices, and whether it keeps
    /// titles and an archive of its own.
    var starting = SessionStarting.inFolders
    var choices: [StartChoice] = []
    func startChoices() async throws -> [StartChoice] { choices }
    var managesSessions = true

    /// How its Sessions container stands, and the sessions started in it
    /// (title, model, effort, first message); refused, in these words,
    /// while `containerRefusal` is set.
    var containerStatus: ContainerStatus?
    var containerRefusal: String?
    var startedInContainer: [(title: String, model: String?, effort: String?, text: String?)] = []
    func sessionsContainer() async -> ContainerStatus? { containerStatus }
    func startSessionInContainer(agent: AgentKind, by route: AgentRoute?, title: String, model: String?, effort: String?, text: String?) async throws -> SessionInfo {
        if let containerRefusal { throw AgentServerError.message(containerRefusal) }
        startedInContainer.append((title, model, effort, text))
        var info = SessionInfo(id: "in-container-\(startedInContainer.count)", agent: .claude, cwd: "/Volumes/Sessions/Claude/in-container",
                               title: title, model: model, effort: effort, created: 0)
        info.placement = .container
        info.route = route
        return info
    }
    /// What each sync of a transcript asked for, and the answers the test
    /// has for it, given in order; `answersTranscripts`, whether it gives
    /// any (looked for every few milliseconds, rather than once a minute).
    private(set) var transcriptAsks: [(since: Int, generation: Int, after: String?)] = []
    var transcriptAnswers: [Envelope] = []
    var answersTranscripts = false
    func transcript(of session: String, since revision: Int, generation: Int, after: String?) async throws -> Envelope {
        transcriptAsks.append((revision, generation, after))
        // Nothing moves: held, as a server holds it, until the test answers.
        while !Task.isCancelled {
            if !transcriptAnswers.isEmpty { return transcriptAnswers.removeFirst() }
            try await Task.sleep(nanoseconds: answersTranscripts ? 5_000_000 : 60_000_000_000)
        }
        throw CancellationError()
    }
    func commands(for session: String) async throws -> [SlashCommand] { [] }
    func resumable(agent: AgentKind, cwd: String) async throws -> [ResumableSession] { [] }
    func relocateSessions(from cwd: String, to destination: String) async throws -> [SessionInfo] { [] }
    func folders(at path: String) async throws -> FolderListing { FolderListing(path: path, folders: []) }
    func makeFolder(_ path: String) async throws -> String { path }
    func fileData(path: String) async throws -> String { "" }
    func upload(base64: String, name: String) async throws -> String { name }
    func search(_ query: String) async throws -> [SearchHit] { [] }
}

struct ScriptedProvider: AgentServerProvider {
    let id = "scripted"
    let title = "Scripted"
    @MainActor static var server = ScriptedServer()
    /// A server of its own for a record, by the record's id; the shared
    /// one for the rest.
    @MainActor static var servers: [String: ScriptedServer] = [:]
    @MainActor func makeServer(for record: AgentServerRecord) -> any AgentServer { Self.servers[record.id] ?? Self.server }
}

@MainActor
final class MemorySettings: VisorSettingsService {
    var values: [String: String] = [:]
    func get(key: String) -> String { values[key] ?? "" }
    func set(key: String, value: String) { values[key] = value }
}

/// Settings whose secrets refuse every write while `refusing`.
@MainActor
final class RefusingSecrets: VisorSettingsService {
    var values: [String: String] = [:]
    var secrets: [String: String] = [:]
    var refusing = true
    func get(key: String) -> String { values[key] ?? "" }
    func set(key: String, value: String) { values[key] = value }
    func secret(key: String) -> String { secrets[key] ?? "" }
    func setSecret(key: String, value: String) { if !refusing { secrets[key] = value } }
}

@MainActor
final class HelloFlowTests: XCTestCase {
    private var server: ScriptedServer!

    override func setUp() async throws {
        try await super.setUp()
        AgentServerConnection.cache = .inMemory()
        server = ScriptedServer()
        ScriptedProvider.server = server
        AgentServerProviders.register(ScriptedProvider())
        VisorHost.settings = MemorySettings()
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func testSignInThenChannel() async {
        let host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
        XCTAssertEqual(host.state, .connected)
        XCTAssertEqual(host.record.name, "Scripted Mac")
        XCTAssertTrue(host.record.everConnected)
        XCTAssertEqual(server.channels, 1)
    }

    func testARefusedSignInAsksTheUser() async {
        server.signIn = .failure(AgentServerError.needsAuthentication)
        let host = AgentServerConnection(record: AgentServerRecord(name: "Other", address: "other.example", provider: "scripted"))
        host.connect()
        await settle()
        XCTAssertEqual(host.state, .needsAuthentication)
        XCTAssertTrue(host.state.wantsAuthentication)
        // No channel was opened, and nothing keeps retrying.
        XCTAssertEqual(server.channels, 0)
        XCTAssertEqual(host.badge, .unreachable)

        // With the credentials saved, the server lets it in.
        server.signIn = .success("Other Mac")
        host.update { $0.secret = "pearl-grove" }
        host.connect()
        await settle()
        XCTAssertEqual(host.state, .connected)
        XCTAssertEqual(host.record.name, "Other Mac")
    }

    /// After a drop the channel is tried again after 2, 4, 8 and 16
    /// seconds, then every 30.
    func testTheRetrySchedule() {
        XCTAssertEqual((1...7).map(AgentServerConnection.retryDelay(afterAttempt:)), [2, 4, 8, 16, 30, 30, 30])
    }

    func testADropIsRetriedOnTheSchedule() async {
        let host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
        server.signIn = .failure(AgentServerError.message("away"))
        server.drop("No answer to a heartbeat")
        await settle()
        XCTAssertEqual(host.state, .offline("message(\"away\")"), "opened again at once, which failed")
        XCTAssertTrue(server.pauses.contains(2000))
        server.elapse(2000)
        await settle()
        XCTAssertTrue(server.pauses.contains(4000), "the sign-in failed again: the next wait is twice as long")
        server.signIn = .success("Scripted Mac")
        server.elapse(4000)
        await settle()
        XCTAssertEqual(host.state, .connected)
        XCTAssertEqual(server.channels, 2)
    }

    /// Back in front: a server that is not connected is tried at once,
    /// from the start of the schedule; one that looks connected is asked
    /// whether it is, and opened afresh only if it does not answer; one
    /// waiting for the user to sign in is left alone.
    func testComingBackToTheFrontReconnects() async {
        let host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
        host.resume()
        await settle()
        XCTAssertEqual(server.verified, 1)
        XCTAssertEqual(server.channels, 1, "it answered: nothing is reopened")

        server.alive = false
        host.resume()
        await settle()
        XCTAssertEqual(server.channels, 2, "it did not: opened afresh")
        XCTAssertEqual(host.state, .connected)

        // Dropped, and waiting out a retry: the front does not wait.
        server.signIn = .failure(AgentServerError.message("away"))
        server.drop("connection lost")
        await settle()
        server.elapse(2000)
        await settle()
        XCTAssertEqual(host.state, .offline("message(\"away\")"))
        server.signIn = .success("Scripted Mac")
        host.resume()
        await settle()
        XCTAssertEqual(host.state, .connected)
        XCTAssertEqual(server.channels, 3)

        // Asked to sign in: coming to the front does not retry by itself.
        let other = ScriptedServer()
        other.signIn = .failure(AgentServerError.needsAuthentication)
        ScriptedProvider.server = other
        let locked = AgentServerConnection(record: AgentServerRecord(name: "", address: "other.example", provider: "scripted"))
        locked.connect()
        await settle()
        locked.resume()
        await settle()
        XCTAssertEqual(locked.state, .needsAuthentication)
        XCTAssertEqual(other.channels, 0)
    }

    /// A channel that was up and goes (a heartbeat unanswered, the app
    /// back from the background with its socket dead) is opened again at
    /// once, and the server is shown as connected all the while; only if
    /// that fails is it offline, and the schedule starts.
    func testAChannelThatGoesIsOpenedAgainStillShownConnected() async {
        let host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
        server.drop("connection lost")
        XCTAssertEqual(host.state, .connected)
        await settle()
        XCTAssertEqual(server.channels, 2, "opened again at once")
        XCTAssertEqual(host.state, .connected)
        XCTAssertFalse(server.pauses.contains(2000), "no wait")

        // Back in front with a channel that does not answer: the same.
        server.alive = false
        server.hangs = true
        host.resume()
        await settle()
        XCTAssertEqual(host.state, .connected, "still shown connected while it is opened again")
        host.resume()
        await settle()
        XCTAssertEqual(server.verified, 1, "coming back again meanwhile leaves the reopen to finish")
        // The earlier sign-ins' timeouts end with it, answered long since.
        while server.pauses.contains(5000) { server.elapse(5000) }
        await settle()
        XCTAssertEqual(host.state, .offline("No answer to the sign-in"), "it failed: offline")
        server.hangs = false
        server.elapse(2000)
        await settle()
        XCTAssertEqual(host.state, .connected)
    }

    /// Coming to the front while a sign-in is on its way (the launch's own
    /// first try, as the app first comes to the front) leaves it to finish.
    func testComingToTheFrontWhileConnectingLeavesIt() async {
        server.hangs = true
        let host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
        host.resume()
        await settle()
        XCTAssertEqual(server.pauses.filter { $0 == AgentServerConnection.signInTimeout }.count, 1, "one sign-in, not two")
        XCTAssertEqual(host.state, .connecting)
    }

    /// A channel opened again underneath that takes a while shows the
    /// server as connecting.
    func testAQuietReopenThatTakesAWhileShowsConnecting() async {
        let host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
        server.hangs = true
        server.drop("connection lost")
        await settle()
        XCTAssertEqual(host.state, .connected)
        server.elapse(AgentServerConnection.quietHold)
        await settle()
        XCTAssertEqual(host.state, .connecting)
    }

    /// Going to the background starts the schedule over: a server that had
    /// worked its way up to long waits is tried at once on coming back, and
    /// if that fails, two seconds later — not after the long wait it was on.
    func testTheBackgroundResetsTheSchedule() async {
        let host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
        server.signIn = .failure(AgentServerError.message("away"))
        server.drop("connection lost")
        await settle()
        for wait: Int32 in [2000, 4000, 8000] {
            XCTAssertTrue(server.pauses.contains(wait))
            server.elapse(wait)
            await settle()
        }
        XCTAssertTrue(server.pauses.contains(16_000), "four failures in")

        host.suspend()
        host.resume()
        await settle()
        XCTAssertTrue(server.pauses.contains(2000), "tried at once, failed, and back to two seconds")
        server.signIn = .success("Scripted Mac")
        server.elapse(2000)
        await settle()
        XCTAssertEqual(host.state, .connected)
    }

    /// A sign-in that never answers is given up after five seconds and
    /// retried on the schedule, rather than waited on.
    func testASignInThatNeverAnswersIsGivenUp() async {
        server.hangs = true
        let host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
        XCTAssertEqual(host.state, .connecting)
        server.elapse(5000)
        await settle()
        XCTAssertEqual(host.state, .offline("No answer to the sign-in"))
        server.hangs = false
        server.elapse(2000)
        await settle()
        XCTAssertEqual(host.state, .connected)
    }

    /// The log says what happened to each server, and when.
    func testTheLogSaysWhatHappened() async {
        ConnectionLog.shared.clear()
        let host = AgentServerConnection(record: AgentServerRecord(name: "Book", address: "book.example", provider: "scripted"))
        host.connect()
        await settle()
        server.signIn = .failure(AgentServerError.message("away"))
        server.drop("No answer to a heartbeat")
        await settle()
        server.elapse(2000)
        await settle()
        host.suspend()
        let text = ConnectionLog.shared.text
        for expected in ["Book: connect asked for", "Book: signing in", "signed in after", "Scripted Mac: connected: welcome",
                         "dropped: No answer to a heartbeat; opening it again at once, still shown connected",
                         "signing in by book.example, still shown connected", "retry 1 in 2 s", "signing in (retry 1)", "sign-in failed after",
                         "retry 2 in 4 s", "retry schedule reset"] {
            XCTAssertTrue(text.contains(expected), "no \"\(expected)\" in:\n\(text)")
        }
    }

    /// Every minute the sessions are asked for outright: taken as the list
    /// while the channel is up, and the cue to open it again at once when
    /// it is down and the server answers.
    func testTheMinutePollIsTheBackup() async {
        let host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
        XCTAssertTrue(server.pauses.contains(60_000))
        server.listed = .success([SessionInfo(id: "s1", agent: .claude, cwd: "/tmp", title: "Polled", created: 0)])
        server.elapse(60_000)
        await settle()
        XCTAssertEqual(server.asked, 1)
        XCTAssertEqual(host.sessions.map(\.title), ["Polled"], "a list the channel did not bring")

        // The channel drops and the retries find nothing; the poll does.
        server.signIn = .failure(AgentServerError.message("away"))
        server.drop("connection lost")
        await settle()
        server.elapse(2000)
        await settle()
        XCTAssertEqual(host.state, .offline("message(\"away\")"))
        server.signIn = .success("Scripted Mac")
        server.elapse(60_000)
        await settle()
        XCTAssertEqual(host.state, .connected, "reopened on the poll's answer, not at the next retry")
    }

    /// A session command goes to the server as the typed action, and
    /// ending a session is one too.
    func testCommandsReachTheServerAsActions() async {
        let host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
        host.subscribe("s1")
        host.rename("s1", title: "Plans")
        host.end("s1")
        await settle()
        XCTAssertEqual(server.subscribed, ["s1"])
        XCTAssertEqual(server.actions.map(\.0), [.rename(title: "Plans"), .end])
        XCTAssertEqual(server.actions.map(\.1), ["s1", "s1"])
    }

    /// The agent's questions answered from a client: the answers go with
    /// the approval, allowed; no answers is a refusal. A permission is
    /// allowed or denied with none.
    func testAQuestionsAnswersGoWithTheApproval() async {
        let host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
        host.answer("s1", id: "q1", answers: ["Which color?": "Blue"])
        host.answer("s1", id: "q2", answers: nil)
        host.approve("s1", id: "p1", allow: true)
        await settle()
        XCTAssertEqual(server.actions.map(\.0), [.approve(id: "q1", allow: true, answers: ["Which color?": "Blue"]),
                                                .approve(id: "q2", allow: false, answers: nil),
                                                .approve(id: "p1", allow: true, answers: nil)])
    }

    func testPasswordsAreKeptAsSecrets() {
        let settings = MemorySettings()
        VisorHost.settings = settings
        // Saved as an earlier build did: the password inside the config.
        settings.values["hosts"] = #"[{"id":"h1","name":"Mini","host":"mini.example","password":"pearl-grove","backend":"scripted"}]"#
        let store = VisorStore()
        XCTAssertEqual(store.servers.first?.record.secret, "pearl-grove")
        XCTAssertEqual(store.servers.first?.record.address, "mini.example")
        XCTAssertEqual(store.servers.first?.record.provider, "scripted")
        // Moved out of the record into the secrets, and read from there;
        // the list itself moved out of the plain settings into the kept.
        XCTAssertEqual(settings.get(key: "hosts"), "")
        XCTAssertTrue(settings.kept(key: "hosts").contains("mini.example"))
        XCTAssertFalse(settings.kept(key: "hosts").contains("pearl-grove"))
        XCTAssertEqual(settings.secret(key: "password.h1"), "pearl-grove")
        XCTAssertEqual(VisorStore().servers.first?.record.secret, "pearl-grove")
        // Removing the server forgets its secret.
        store.remove(store.servers[0])
        XCTAssertEqual(settings.secret(key: "password.h1"), "")
    }

    /// Deleting the app and installing it again clears its plain settings
    /// (UserDefaults) and keeps its keychain: the computers, their
    /// passwords and the device's id come back.
    func testComputersSurviveAReinstall() {
        let settings = MemorySettings()
        VisorHost.settings = settings
        settings.values["hosts"] = #"[{"id":"h1","name":"Mini","host":"http://mini.example:7433","backend":"scripted"}]"#
        settings.setSecret(key: "password.h1", value: "pearl-grove")
        _ = VisorStore()
        // The reinstall: everything but the secrets gone.
        settings.values = settings.values.filter { $0.key.hasPrefix("secret.") }
        let store = VisorStore()
        XCTAssertEqual(store.servers.map(\.record.name), ["Mini"])
        XCTAssertEqual(store.servers.first?.record.address, "http://mini.example:7433")
        XCTAssertEqual(store.servers.first?.record.secret, "pearl-grove")
    }

    /// A keychain that will not take a write (locked, or asking with no
    /// one there to answer) loses nothing: the computers stay in the plain
    /// settings, and are moved once it takes them.
    func testARefusingKeychainLosesNoComputers() {
        let settings = RefusingSecrets()
        VisorHost.settings = settings
        settings.values["hosts"] = #"[{"id":"h1","name":"Mini","host":"http://mini.example:7433","backend":"scripted"}]"#
        let store = VisorStore()
        XCTAssertEqual(store.servers.map(\.record.name), ["Mini"])
        XCTAssertEqual(VisorStore().servers.map(\.record.name), ["Mini"])
        XCTAssertTrue(settings.get(key: "hosts").contains("mini.example"))
        // The keychain takes writes again: moved on the next read.
        settings.refusing = false
        XCTAssertEqual(VisorStore().servers.map(\.record.name), ["Mini"])
        XCTAssertEqual(settings.get(key: "hosts"), "")
        XCTAssertTrue(settings.secret(key: "hosts").contains("mini.example"))
    }

    func testAConnectionCodeAddsTheComputer() async {
        let store = VisorStore()
        let code = ConnectionCode(name: "Studio Mac", host: "mini.example", password: "pearl-grove")
        XCTAssertNil(store.open("not a code"))
        let host = store.open(code.link)
        XCTAssertEqual(host?.record.address, "mini.example")
        XCTAssertEqual(host?.record.secret, "pearl-grove")
        XCTAssertEqual(host?.record.name, "Studio Mac")
        XCTAssertEqual(host?.record.provider, "visor")
        // The same computer again (a pasted code): updated, not doubled.
        store.open(ConnectionCode(name: "Mini", host: "mini.example", password: "new-pass").encoded)
        XCTAssertEqual(store.servers.count, 1)
        XCTAssertEqual(store.servers.first?.record.secret, "new-pass")
    }
}

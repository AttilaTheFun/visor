// What a session tells the person. Its notifications switched off, it
// pushes nothing but the widget's silent state; the switch is the
// session's, kept and sent with it, and so is each kind's under it. Its
// agent's own notifications (`notify`) are a kind of their own. A turn of mail (another session's
// message, the inbox's notice) tells nothing when it ends; an approval
// asked during it is told as any is, and the person's own message sent
// during it starts a turn of theirs that tells. The session's preview is
// the thread's last regular message, the person's or the agent's, whatever
// began its turn: never mail (the notice, `@@from`, `@@to`) nor a tool row.

import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

/// An agent that writes down what it is sent.
@MainActor
private final class QuietAgent: AgentProcess {
    let events: AsyncStream<AgentEvent>
    private let emit: AsyncStream<AgentEvent>.Continuation
    var skipPermissions = true
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }
    var said: [String] = []

    init() { (events, emit) = AsyncStream.makeStream() }

    func send(_ text: String) throws { said.append(text) }
    func start() throws {}
    func startsTurn(_ text: String) -> Bool { true }
    func interrupt() { said.append("stop") }
    func stop() {}
    func end(within deadline: Duration) async {}
}

/// An agent whose prompts are answered through it (as a driven one's are).
@MainActor
private final class DecidingAgent: AgentProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = false
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }
    var decided: [String] = []

    init() { (events, _) = AsyncStream.makeStream() }

    func send(_ text: String) throws {}
    func start() throws {}
    func startsTurn(_ text: String) -> Bool { true }
    func interrupt() {}
    func stop() {}
    func end(within deadline: Duration) async {}
    func decide(_ request: String, allow: Bool, answers: [String: String]?) -> Bool {
        decided.append(request)
        return true
    }
}

extension ServerTests {
@Suite @MainActor final class SessionNotificationsTests {
    private var server: VisorServer!
    /// The kinds pushed, and the states pushed silently, in order.
    private var said: [String] = []
    private var states: [String] = []

    init() async throws {
        TestPlatform.install()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-session-notifications-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: 7968)
        server.onPush = { [unowned self] _, _, _, kind in self.said.append(kind) }
        server.onStatusPush = { [unowned self] _, status in self.states.append(status) }
    }

    isolated deinit {
        server.stop()
    }

    private func record(_ id: String, _ title: String, agent: QuietAgent? = nil, busy: Bool = false) -> SessionRecord {
        var info = SessionInfo(id: id, agent: .claude, cwd: "/tmp", title: title, created: 0)
        info.busy = busy
        let record = SessionRecord(info: info, process: agent ?? QuietAgent(),
                                   entries: [TranscriptEntry(id: id + "-u1", role: .user, text: "Build it"),
                                             TranscriptEntry(id: id + "-a1", role: .assistant, text: "Built.")])
        record.noteLatest(at: 0)
        return record
    }

    /// `send_message` from `caller` to `target`, as its agent asks it.
    private func send(_ text: String, from caller: String, to target: String) {
        var e = Envelope(type: "agent")
        e.token = server.agentToken(for: caller)
        e.client = caller
        e.mode = "send"
        e.session = target
        e.text = text
        e.id = "r1"
        #expect(server.agentReply(e).error == nil)
    }

    private func approval(_ id: String) -> ApprovalRequest { ApprovalRequest(id: id, tool: "Bash", summary: "rm -rf build") }

    // MARK: The switch

    /// Off: no push for a turn finished, an approval waiting or a failure,
    /// but the widget's silent state still goes. On again: as before.
    @Test func testASessionSwitchedOffPushesOnlyItsState() {
        let session = record("s", "Halo", busy: true)
        server.sessions = [session]
        server.notifyPushes()
        server.perform(.notifications(session: "s", on: false), from: nil)
        #expect(session.info.notifications == false)

        _ = session.apply(.busy(false))
        server.notifyPushes()
        session.setPendingApproval(approval("a1"))
        server.notifyPushes()
        _ = session.apply(.failure("boom"))
        server.notifyPushes()
        #expect(said.isEmpty, "muted: neither the turn, the approval nor the failure")
        #expect(states == ["idle", "waiting"], "the widget still hears of each change of state")

        // On again: told as ever.
        server.perform(.notifications(session: "s", on: true), from: nil)
        session.setPendingApproval(nil)
        _ = session.apply(.busy(true))
        server.notifyPushes()
        _ = session.apply(.busy(false))
        server.notifyPushes()
        #expect(said == ["turn"])
        session.setPendingApproval(approval("a2"))
        server.notifyPushes()
        #expect(said == ["turn", "permission"])
    }

    /// Each approval asked is told, not only the first of a run of them
    /// (one that timed out unanswered is followed by the next at once); and
    /// one left unanswered is told once more after ten minutes, so a
    /// session that asks before acting isn't blocked unseen.
    @Test func testEveryApprovalIsToldAndOneLeftWaitingIsToldAgain() {
        var bodies: [String] = []
        server.onPush = { [unowned self] _, body, _, kind in self.said.append(kind); bodies.append(body) }
        let session = record("w", "Apple")
        server.sessions = [session]
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        server.notifyPushes(now: start)
        session.setPendingApproval(approval("a1"))
        server.notifyPushes(now: start)
        session.setPendingApproval(approval("a2"))
        server.notifyPushes(now: start.addingTimeInterval(1))
        #expect(said == ["permission", "permission"], "the next one too, with none between")
        server.notifyPushes(now: start.addingTimeInterval(9 * 60))
        #expect(said.count == 2, "not yet")
        server.notifyPushes(now: start.addingTimeInterval(10 * 60 + 1))
        #expect(said == ["permission", "permission", "permission"])
        #expect(bodies.last == "Still waiting for approval (10 min): rm -rf build")
        server.notifyPushes(now: start.addingTimeInterval(30 * 60))
        #expect(said.count == 3, "once")
    }

    /// Visor's own tools are never held for approval: a session that asks
    /// before acting can still message and notify. Anything else, a server
    /// Visor passes on among it, waits as ever.
    @Test func testVisorsOwnToolsAreAllowedWithoutAsking() {
        let agent = DecidingAgent()
        let session = record("own", "Asks", agent: nil)
        session.replaceProcess(agent)
        server.sessions = [session]
        server.handle(.question(ApprovalRequest(id: "q1", tool: "mcp__visor__send_message", summary: "To Manager")), from: session)
        #expect(agent.decided == ["q1"] && session.info.pendingApproval == nil)
        server.handle(.question(ApprovalRequest(id: "q2", tool: "mcp__visor__gh__pr_merge", summary: "Merge")), from: session)
        #expect(session.info.pendingApproval?.id == "q2", "a passed-on server's tool waits")
        server.handle(.question(ApprovalRequest(id: "q3", tool: "mcp__visor__move_into_admin", summary: "")), from: session)
        #expect(session.info.pendingApproval?.id == "q3", "the admin moves wait")
        #expect(agent.decided == ["q1"])
        #expect(VisorServer.isVisorOwnTool("notify") && VisorServer.isVisorOwnTool("mcp__visor__wake_me") && !VisorServer.isVisorOwnTool("Bash"))
    }

    /// The switch is the session's: on unless switched off, in its info on
    /// the wire (absent is on), kept in the store, and switched over REST.
    @Test func testTheSwitchIsTheSessionsAndKept() throws {
        server.password = "pw"
        let session = record("s", "Halo")
        server.sessions = [session]
        #expect(session.info.notifications, "on by default")
        #expect(session.info.json["notifications"].bool == nil, "on is said by saying nothing")
        // A session from before the switch, or from an older server.
        let older = try JSONDecoder().decode(SessionInfo.self, from: Data(#"{"id":"o","title":"Old"}"#.utf8))
        #expect(older.notifications)
        #expect(older.turnOrigin == nil)

        let answer = server.route(HTTPRequest(method: "POST", path: "/api/sessions/s/notifications",
                                              headers: ["authorization": "Bearer pw"], body: #"{"on":false}"#))
        #expect(answer.status == 200)
        let reply = try #require(Envelope.decode(answer.body))
        #expect(reply.sessions?.first?.notifications == false, "the answer carries the session switched off")
        #expect(session.info.notifications == false)
        #expect(session.info.json["notifications"].bool == false)
        #expect(SessionInfo(json: session.info.json)?.notifications == false, "every client reads it")

        // Written down with the session, and read back.
        let stored = try JSONDecoder().decode(StoredSession.self, from: JSONEncoder().encode(session.stored))
        #expect(stored.info.notifications == false)

        // The socket's envelope, on again.
        #expect(Envelope.decode(Envelope.notifications(session: "s", on: true).encoded())?.on == true)
        server.perform(.notifications(session: "s", on: true), from: nil)
        #expect(session.info.notifications)
    }

    // MARK: Turns of mail

    /// The inbox's notice starts a turn of mail: it pushes nothing and is
    /// not the preview; the unread count still moves. The agent's reply in
    /// it is its latest word, and is the preview (still no push).
    @Test func testAMailTurnIsQuietButItsReplyIsThePreview() {
        let agent = QuietAgent()
        let a = record("A", "Server work")
        let b = record("B", "Client work", agent: agent)
        server.sessions = [a, b]
        server.notifyPushes()
        #expect(b.info.preview == "Built.")

        send("Is the API done?", from: "A", to: "B")
        server.notifyPushes()
        let notice = "[Visor: you have 1 unread message in your inbox; read them with read_inbox]"
        #expect(agent.said == [notice], "the agent is told it has mail, in a turn of its own")
        #expect(b.info.turnOrigin == .mail)
        #expect(b.info.busy)
        #expect(b.info.unreadMail == 1, "the unread count moves")
        #expect(b.info.preview == "Built.", "the notice is not the preview")

        // Its rows, as the agent's log writes them.
        _ = b.take(fileRow: TranscriptEntry(id: "B-u2", role: .user, text: notice))
        #expect(b.info.preview == "Built.", "nor is the notice's row")
        _ = b.take(fileRow: TranscriptEntry(id: "B-a2", role: .assistant, text: "Told A the API is done."))
        #expect(b.info.preview == "Told A the API is done.", "the agent's reply is its latest message, whatever began the turn")

        server.handle(.busy(false), from: b)
        #expect(said.isEmpty, "a turn of mail ending tells nothing")
        #expect(states == ["working", "idle"], "the widget still hears of it")
        #expect(b.info.turnOrigin == .mail, "the last turn's origin stays until the next")
    }

    /// An agent not yet reading its inbox is handed the message itself,
    /// headed with its sender: a turn of mail too.
    @Test func testAMessageHandedOverIsMailToo() {
        let agent = QuietAgent()
        let a = record("A", "Server work")
        let b = record("B", "Client work", agent: agent)
        b.takesMail = false
        server.sessions = [a, b]
        server.notifyPushes()
        send("Is the API done?", from: "A", to: "B")
        server.notifyPushes()
        #expect(agent.said.first?.hasPrefix("[Message from the Visor session “Server work” (A)") == true)
        #expect(b.info.turnOrigin == .mail)
        #expect(b.info.preview == "Built.")
        server.handle(.busy(false), from: b)
        #expect(said.isEmpty)
    }

    /// Logan's Manager session (20 Nov 2026): mail came, the agent read its
    /// inbox and then wrote to the person. The preview is that reply, not
    /// an older one; the notice isn't the preview, nor is a message the
    /// agent sends another session (`@@to`). The turn still tells nothing.
    @Test func testTheReplyAfterMailIsThePreview() {
        let agent = QuietAgent()
        let a = record("A", "Server work")
        let b = record("B", "Client work", agent: agent)
        server.sessions = [a, b]
        server.notifyPushes()
        send("Nimbus lends every machine now", from: "A", to: "B")
        server.handle(.busy(true), from: b)
        let notice = "[Visor: you have 1 unread message in your inbox; read them with read_inbox]"
        _ = b.take(fileRow: TranscriptEntry(id: "B-u2", role: .user, text: notice))
        #expect(b.info.preview == "Built.", "the notice is not the preview")
        _ = b.take(fileRow: TranscriptEntry(id: "B-t2", role: .tool, text: "1 message", toolName: "tool_result"))
        #expect(b.info.preview == "Built.", "nor a tool call")
        let reply = "Nimbus can now lend every kind of machine: Ubuntu, Windows, Mac and iPhone simulators, and Android containers."
        _ = b.take(fileRow: TranscriptEntry(id: "B-a2", role: .assistant, text: reply))
        #expect(b.info.preview == reply, "the agent's latest message, though its turn began from mail")
        let sent = AgentMessageMarkers.outboundText(to: "Server work", on: "mini", body: "Thanks, noted.")
        _ = b.take(fileRow: TranscriptEntry(id: "B-a3", role: .assistant, text: sent))
        #expect(b.info.preview == reply, "a message to another session is not the preview")
        server.handle(.busy(false), from: b)
        #expect(said.isEmpty, "the turn of mail still tells nothing")
        // Read back after a restart: the same.
        #expect(SessionRecord.latestPreview(in: b.entries) == reply)
    }

    /// The person's message sent during a turn of mail waits, keeps its
    /// origin, and starts a turn of theirs once the mail's ends: that one
    /// is the preview, and tells.
    @Test func testThePersonsMessageDuringMailIsTheirs() throws {
        let agent = QuietAgent()
        let a = record("A", "Server work")
        let b = record("B", "Client work", agent: agent)
        server.sessions = [a, b]
        server.notifyPushes()
        send("Is the API done?", from: "A", to: "B")
        // The agent says its turn began, as it does once handed the words:
        // the turn stays the mail's.
        server.handle(.busy(true), from: b)
        #expect(b.info.turnOrigin == .mail)

        server.perform(.send(session: "B", text: "Ship it"), from: nil)
        #expect(b.info.queued == ["Ship it"], "it waits for the turn of mail")
        #expect(b.queuedOrigins == [.user])
        // Kept with the queue through a restart.
        let stored = try JSONDecoder().decode(StoredSession.self, from: JSONEncoder().encode(b.stored))
        #expect(stored.queuedOrigins == [.user])

        server.handle(.busy(false), from: b)
        #expect(said.isEmpty, "the turn of mail ending tells nothing")
        #expect(agent.said.last == "Ship it")
        #expect(b.info.turnOrigin == .user)
        #expect(b.info.preview == "Ship it", "the person's own words are the preview at once")
        server.handle(.busy(true), from: b)
        #expect(b.info.turnOrigin == .user)

        _ = b.take(fileRow: TranscriptEntry(id: "B-u3", role: .user, text: "Ship it"))
        _ = b.take(fileRow: TranscriptEntry(id: "B-a3", role: .assistant, text: "Shipped."))
        #expect(b.info.preview == "Shipped.")
        server.handle(.busy(false), from: b)
        #expect(said == ["turn"], "the person's turn tells as ever")

        // And mail after it changes nothing the person sees.
        send("Thanks", from: "A", to: "B")
        server.handle(.busy(true), from: b)
        #expect(b.info.turnOrigin == .mail)
        server.handle(.busy(false), from: b)
        #expect(said == ["turn"])
        #expect(b.info.preview == "Shipped.", "the mail's prompt is not the preview")
    }

    /// An approval asked during a turn of mail is told as any is — unless
    /// the session's notifications are off.
    @Test func testAnApprovalDuringMailStillTells() {
        let a = record("A", "Server work")
        let b = record("B", "Client work")
        server.sessions = [a, b]
        server.notifyPushes()
        send("Run the migration", from: "A", to: "B")
        server.notifyPushes()
        #expect(b.info.turnOrigin == .mail)
        b.setPendingApproval(approval("a1"))
        server.notifyPushes()
        #expect(said == ["permission"])

        b.setPendingApproval(nil)
        server.notifyPushes()
        server.perform(.notifications(session: "B", on: false), from: nil)
        b.setPendingApproval(approval("a2"))
        server.notifyPushes()
        #expect(said == ["permission"], "switched off: not even an approval")
    }

    /// A turn the agent begins with nothing handed to it (a goal's next
    /// step, a loop waking) is the server's, and tells when it ends, even
    /// after a turn of mail.
    @Test func testATurnTheAgentBeganItselfIsTheSystems() {
        let a = record("A", "Server work")
        let b = record("B", "Client work")
        server.sessions = [a, b]
        server.notifyPushes()
        send("FYI", from: "A", to: "B")
        server.notifyPushes()
        server.handle(.busy(false), from: b)
        #expect(b.info.turnOrigin == .mail)
        server.handle(.busy(true), from: b)
        #expect(b.info.turnOrigin == .system)
        server.handle(.busy(false), from: b)
        #expect(said == ["turn"])
    }

    /// The server's restart nudge waits in the queue as the server's.
    @Test func testANudgeIsTheSystems() {
        let b = record("B", "Client work", busy: true)
        server.sessions = [b]
        b.enqueue(VisorServer.restartNudge, first: true, origin: .system)
        b.enqueue("[Visor: you have 2 unread messages in your inbox; read them with read_inbox]", origin: .mail)
        b.enqueue("And the tests?")
        #expect(b.queuedOrigins == [.system, .mail, .user])
        // A queue from before origins were kept: told by its words.
        #expect(SessionRecord.origin(of: VisorServer.restartNudge) == .system)
        #expect(SessionRecord.origin(of: "[Visor: you have 2 unread messages in your inbox; read them with read_inbox]") == .mail)
        #expect(SessionRecord.origin(of: "And the tests?") == .user)
        b.unqueue("[Visor: you have 2 unread messages in your inbox; read them with read_inbox]")
        #expect(b.queuedOrigins == [.system, .user])
    }

    // MARK: The preview

    /// The preview is the thread's last regular message, the person's or
    /// the agent's, as a messages app shows it: whatever began its turn.
    /// It passes over mail's prompt, whatever form it came in, a reply
    /// that is itself a message to another session, tool rows and the
    /// server's own nudge, but not the agent's reply in a turn of mail,
    /// nor its reply to the nudge.
    @Test func testThePreviewIsTheLatestAgentMessage() {
        let notice = "[Visor: you have 1 unread message in your inbox; read them with read_inbox]"
        let header = "[Message from the Visor session “Server work” (A) on mini (server s1), to this session “Client work” (B) on mini — "
            + "not from the user. To answer, use send_message with session A and server s1.]\n\nIs the API done?"
        let marked = AgentMessageMarkers.inboundText(from: "Server work", on: "mini", body: "Is the API done?")
        let sent = AgentMessageMarkers.outboundText(to: "Server work", on: "mini", body: "Done.")
        let mine = [TranscriptEntry(id: "u1", role: .user, text: "Build it"),
                    TranscriptEntry(id: "a1", role: .assistant, text: "Built.")]
        for mail in [notice, header, marked] {
            let rows = mine + [TranscriptEntry(id: "u2", role: .user, text: mail),
                               TranscriptEntry(id: "t2", role: .tool, text: "ok", toolName: "tool_result"),
                               TranscriptEntry(id: "a2", role: .assistant, text: "Answered A.")]
            #expect(SessionRecord.latestPreview(in: rows) == "Answered A.", "\(mail)")
            // A reply to another session in it (`@@to`) is not the preview.
            #expect(SessionRecord.latestPreview(in: rows + [TranscriptEntry(id: "a3", role: .assistant, text: sent)]) == "Answered A.")
            // A turn of mail with no words yet but tools: what came before.
            #expect(SessionRecord.latestPreview(in: Array(rows.prefix(4))) == "Built.")
            // Just begun: the mail's prompt alone.
            #expect(SessionRecord.latestPreview(in: mine + [rows[2]]) == "Built.")
            // The person's message after it is theirs.
            #expect(SessionRecord.latestPreview(in: rows + [TranscriptEntry(id: "u3", role: .user, text: "Ship it")]) == "Ship it")
        }
        // A reply to the person that is a message to another session.
        #expect(SessionRecord.latestPreview(in: [TranscriptEntry(id: "u1", role: .user, text: "Tell A"),
                                                 TranscriptEntry(id: "a1", role: .assistant, text: sent)]) == "Tell A")
        // The person's message is the preview until the agent replies; a
        // tool call after it changes nothing.
        let asked = mine + [TranscriptEntry(id: "u2", role: .user, text: "And the tests?")]
        #expect(SessionRecord.latestPreview(in: asked) == "And the tests?")
        #expect(SessionRecord.latestPreview(in: asked + [TranscriptEntry(id: "t2", role: .tool, text: "ok", toolName: "tool_result"),
                                                         TranscriptEntry(id: "a2", role: .assistant, text: "")]) == "And the tests?")
        #expect(SessionRecord.latestPreview(in: asked + [TranscriptEntry(id: "a2", role: .assistant, text: "They pass.")]) == "They pass.")
        // The person's answers to the agent's questions are theirs, as the
        // thread shows them.
        #expect(SessionRecord.latestPreview(in: mine + [TranscriptEntry(id: "q1", role: .tool, text: "Which?\n**Both**", toolName: "answers")])
            == "Which?\n**Both**")
        // The server's nudge is no word, its reply is.
        #expect(SessionRecord.latestPreview(in: mine + [TranscriptEntry(id: "u2", role: .user, text: VisorServer.resumeNudge),
                                                        TranscriptEntry(id: "a2", role: .assistant, text: "Picked it up.")]) == "Picked it up.")
        #expect(SessionRecord.latestPreview(in: mine + [TranscriptEntry(id: "u2", role: .user, text: VisorServer.resumeNudge)]) == "Built.")
    }

    /// The session's rules, as the server and every client read them.
    @Test func testWhatASessionTells() {
        var info = SessionInfo(id: "s", agent: .claude, cwd: "/tmp", title: "Halo", created: 0)
        #expect(PushKind.allCases.allSatisfy(info.tells), "a session from before origins: the person's, every kind")
        #expect(!info.switchesNotificationKinds, "from a server before 0.82: no kinds of its own")
        info.turnOrigin = .mail
        #expect(!info.tells(.turn) && !info.tells(.goal) && !info.tells(.failed), "a turn of mail's end")
        #expect(info.tells(.permission) && info.tells(.question) && info.tells(.custom))
        info.turnOrigin = .system
        #expect(info.tells(.turn))
        info.notificationsOff = [PushKind.turn.rawValue, PushKind.custom.rawValue]
        #expect(!info.tells(.turn) && !info.tells(.custom))
        #expect(info.tells(.goal) && info.tells(.permission))
        info.notifications = false
        #expect(!PushKind.allCases.contains(where: info.tells), "switched off: no kind")
        info.turnOrigin = .mail
        info.notification = SessionNotification(id: "n1", text: "Halfway", at: 5)
        let back = SessionInfo(json: info.json)
        #expect(back?.turnOrigin == .mail)
        #expect(back?.notifications == false)
        #expect(back?.notificationsOff == ["turn", "custom"])
        #expect(back?.notification == SessionNotification(id: "n1", text: "Halfway", at: 5))
        let decoded = try? JSONDecoder().decode(SessionInfo.self, from: JSONEncoder().encode(info))
        #expect(decoded?.notificationsOff == ["turn", "custom"] && decoded?.notification?.id == "n1", "and as the store keeps it")
    }

    // MARK: Each kind

    /// A session made here lists its kinds (none off), so clients show
    /// their switches. One kind off: no push of it, the others as ever; an
    /// approval and a question are kinds of their own.
    @Test func testAKindSwitchedOffIsNotPushed() throws {
        server.password = "pw"
        let session = record("s", "Halo", busy: true)
        server.sessions = [session]
        #expect(session.info.notificationsOff == [], "listed, none off")
        #expect(session.info.json["notificationsOff"].array?.isEmpty == true, "and said so on the wire")
        server.notifyPushes()

        server.perform(.notificationKind(session: "s", kind: .turn, on: false), from: nil)
        server.perform(.notificationKind(session: "s", kind: .permission, on: false), from: nil)
        #expect(session.info.notificationsOff == ["turn", "permission"])
        #expect(session.info.notifications, "the session's own switch as it was")
        _ = session.apply(.busy(false))
        server.notifyPushes()
        session.setPendingApproval(approval("a1"))
        server.notifyPushes()
        #expect(said.isEmpty, "neither the turn nor the approval")
        #expect(states == ["idle", "waiting"], "the widget still hears of each change of state")

        session.setPendingApproval(nil)
        server.notifyPushes()
        var question = approval("q1")
        question.questions = [AgentQuestion(question: "Which branch?", options: [])]
        session.setPendingApproval(question)
        server.notifyPushes()
        #expect(said == ["question"], "a question is its own kind, still on")

        // Switched on again over REST, as a client does: kept with the session.
        let answer = server.route(HTTPRequest(method: "POST", path: "/api/sessions/s/notificationKind",
                                              headers: ["authorization": "Bearer pw"], body: #"{"text":"turn","on":true}"#))
        #expect(answer.status == 200)
        #expect(session.info.notificationsOff == ["permission"])
        let stored = try JSONDecoder().decode(StoredSession.self, from: JSONEncoder().encode(session.stored))
        #expect(stored.info.notificationsOff == ["permission"])
        // A kind the server doesn't know changes nothing.
        var unknown = Envelope(type: "notificationKind")
        unknown.session = "s"; unknown.text = "nonsense"; unknown.on = false
        server.perform(unknown, from: nil)
        #expect(session.info.notificationsOff == ["permission"])
    }

    // MARK: The agent's own

    /// `notify`, as its agent asks it: pushed as a custom notification and
    /// kept on the session (a new id each time), one a minute at most;
    /// refused, saying why, when custom ones or the session's are off, or
    /// within the minute; empty words are an error.
    @Test func testTheAgentsOwnNotification() {
        let session = record("s", "Manager")
        server.sessions = [session]
        server.notifyPushes()
        var pushed: [(title: String, body: String)] = []
        server.onPush = { [unowned self] title, body, _, kind in
            self.said.append(kind)
            pushed.append((title, body))
        }
        func notify(_ text: String) -> Envelope {
            var e = Envelope(type: "agent")
            e.token = server.agentToken(for: "s")
            e.client = "s"
            e.mode = "notify"
            e.text = text
            e.id = "n"
            var answer: Envelope?
            server.answerAgent(e) { answer = $0 }
            return answer ?? Envelope(type: "none")
        }

        let first = notify("Hourly: 3 PRs merged, CI green.")
        #expect(first.error == nil, "\(first.error ?? "")")
        #expect(said == ["custom"])
        #expect(pushed.last?.title == "Manager" && pushed.last?.body == "Hourly: 3 PRs merged, CI green.")
        let id = session.info.notification?.id
        #expect(id != nil)
        // One a minute: the next, at once, is refused, saying when to try.
        let soon = notify("Hourly: nothing new.")
        #expect(soon.error == nil && soon.text?.hasPrefix("Not sent: one notification a minute; try again in ") == true, "\(soon.text ?? "")")
        #expect(said == ["custom"], "not pushed")
        #expect(session.info.notification?.id == id, "the last one kept")
        // A minute on, it goes.
        session.info.notification?.at -= VisorServer.notificationInterval
        _ = notify("Hourly: nothing new.")
        #expect(said == ["custom", "custom"], "told once the minute is up")
        #expect(session.info.notification?.id != id)

        #expect(notify("   ").error != nil, "nothing to say")
        server.perform(.notificationKind(session: "s", kind: .custom, on: false), from: nil)
        let refused = notify("Hourly: still nothing.")
        #expect(refused.error == nil && refused.text?.contains("custom notifications off") == true, "\(refused.text ?? "")")
        server.perform(.notifications(session: "s", on: false), from: nil)
        #expect(notify("Hourly.").text?.contains("notifications off") == true)
        #expect(said == ["custom", "custom"], "nothing pushed while off")
    }

    /// A device registered by a client before 0.82, which muted "waiting",
    /// is sent neither an approval nor a question; one that wants none
    /// (Settings off) is sent nothing but the widget's silent state.
    @Test func testOlderDevicesMuteBothKindsOfWaiting() {
        var older = Envelope(type: "push")
        older.deviceToken = "ab12"; older.platform = "ios"; older.pushEnvironment = "sandbox"; older.pushTopic = "com.example.app"
        older.pushMuted = [PushKind.waiting]
        #expect(server.registerPush(older))
        var off = Envelope(type: "push")
        off.deviceToken = "cd34"; off.platform = "ios"; off.pushEnvironment = "sandbox"; off.pushTopic = "com.example.app"
        off.pushMuted = PushKind.everyKind
        #expect(server.registerPush(off))
        #expect(server.pushTargets(kind: PushKind.permission.rawValue).isEmpty)
        #expect(server.pushTargets(kind: PushKind.question.rawValue).isEmpty)
        #expect(server.pushTargets(kind: PushKind.turn.rawValue).map(\.token) == ["ab12"])
        #expect(server.pushTargets(kind: nil).map(\.token) == ["ab12", "cd34"])
    }
}
}

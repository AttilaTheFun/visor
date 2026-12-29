// A native session has one agent at a time (VisorServer+NativeDialIn):
// restarting one that works while a message waits started two on the same
// conversation, since the turn's end handed the message over, and that
// started an agent beside the restart's own.

import Foundation
import Synchronization
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

/// Hosting that records the wrappers started, each with a process id of its
/// own, and says each runs until the test ends it.
private final class Hosting: AgentHosting {
    let program: String
    let starts = Mutex<[WrapperStart]>([])
    let ended = Mutex<Set<Int32>>([])
    private static let first: Int32 = 2_147_481_000

    init(program: String) { self.program = program }

    @MainActor func startWrapper(_ start: WrapperStart) throws -> Int32 {
        starts.withLock {
            $0.append(start)
            return Self.first + Int32($0.count)
        }
    }

    func wrapperEnded(_ pid: Int32) -> Int32? { ended.withLock { $0.contains(pid) } ? 1 : nil }

    /// The wrapper started last, ended.
    func endLast() {
        let pid = Self.first + Int32(starts.withLock { $0.count })
        ended.withLock { _ = $0.insert(pid) }
    }

    /// The agents started, by id, in order.
    var agents: [String] { starts.withLock { $0.compactMap { $0.environment["AGENT_ID"]?.components(separatedBy: "@").first } } }
}

/// A dial-in session's process as the server holds it.
@MainActor
private final class WrapperStream: HandingBackProcess {
    let events: AsyncStream<AgentEvent>
    /// What the agent says.
    let says: AsyncStream<AgentEvent>.Continuation
    var skipPermissions = true
    var model: String?
    var effort: String?
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var sent: [String] = []
    var stopped = false
    /// What `lostSends` answers.
    var lost: [String]?
    var takesHandBack: Bool { false }
    var takesModelLive: Bool { false }
    /// As its agent ended: at work, and why.
    var heardWorking = false
    var cutOffWhy: String?

    init() { (events, says) = AsyncStream.makeStream() }

    func send(_ text: String) throws { sent.append(text) }
    func lostSends() -> [String]? { lost }
    func keepLost(_ messages: [String]) { if lost != nil { lost = messages } }
    func start() throws {}
    func interrupt() {}
    func stop() { stopped = true }
    func end(within deadline: Duration) async {}
    func handBack() {}
    func changeModel(_ model: String?, effort: String?) {}
    func setMemoryLimit(_ bytes: UInt64) {}
}

extension ServerTests {
@Suite @MainActor final class OneAgentPerSessionTests {
    private let root: URL
    private let hosting: Hosting
    private let server: VisorServer
    private let logged = LogLines()

    private final class LogLines: Sendable {
        let lines = Mutex<[String]>([])
    }

    init() throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-one-agent-" + UUID().uuidString)
        let helpers = root.appendingPathComponent("Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        _ = FileManager.default.createFile(atPath: helpers.appendingPathComponent("agent-wrapper").path, contents: Data("#!/bin/sh\n".utf8),
                                           attributes: [.posixPermissions: 0o755])
        hosting = Hosting(program: helpers.appendingPathComponent("visor-agent-host").path)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        let logged = logged
        ServerPlatform.current.log = { line in logged.lines.withLock { $0.append(line) } }
        ServerPlatform.current.agentHosts = hosting
        server = VisorServer(port: ServerTestCase.freePort())
        server.drivenProcess = { _ in WrapperStream() }
        server.nativeWrappers.driverURL = "unix:///tmp/visor-one-agent-test.sock"
    }

    isolated deinit {
        server.nativeWrappers.stopWatching()
        server.stop()
        ServerPlatform.current.agentHosts = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// The wrapper of `id`'s agent dials in: its process now.
    @discardableResult
    private func dial(_ id: String) -> (record: SessionRecord, stream: WrapperStream) {
        let stream = WrapperStream()
        let record = server.takeDriven(SessionInfo(id: id, agent: .claude, cwd: root.path, title: id, created: 0), process: stream)
        return (record, stream)
    }

    /// A native session whose agent runs, on `conversation`.
    private func native(_ id: String, conversation: String) -> SessionRecord {
        let record = dial(id).record
        record.move = AgentJobMove(session: id, title: id, resume: conversation, cwd: root.path, runsOn: NativeWrappers.runsOn)
        server.startAgent(record)
        return dial(id).record
    }

    private func eventually(_ seconds: Double = 10, _ done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        return done()
    }

    /// Restart Agent on a working session with a message waiting, twice in
    /// a row: one agent started each time, the one the session then has,
    /// and the message goes over once, behind the nudge.
    @Test func aRestartWithAMessageWaitingStartsOneAgent() throws {
        let record = native("s-restart", conversation: "c-1")
        #expect(hosting.agents.count == 1)
        for round in 1...2 {
            server.handle(.busy(true), from: record)
            server.deliver("waiting \(round)", to: record)
            #expect(record.info.queued == ["waiting \(round)"], "it waits for the turn")

            server.restartAgent(record)
            #expect(hosting.agents.count == 1 + round, "one agent more: \(hosting.agents)")
            #expect(hosting.agents.last == record.move?.agent, "the one the session has")
            #expect(Set(hosting.agents).count == hosting.agents.count, "none started twice")
            #expect(server.nativeWrappers.agents.values.filter { !$0.released }.count == 1)
            #expect(record.info.agentState == .starting && !record.info.busy)
            #expect(record.info.queued == [VisorServer.restartNudge, "waiting \(round)"], "both wait for the new agent")

            let stream = dial("s-restart").stream
            #expect(stream.sent.count == 1, "one turn")
            #expect(stream.sent.first?.components(separatedBy: "waiting \(round)").count == 2, "the message once: \(stream.sent)")
            #expect(stream.sent.first?.hasPrefix(VisorServer.restartNudge) == true, "the nudge first")
            #expect(record.info.queued.isEmpty)
        }
    }

    /// A Codex session's next agent starts only once the one before has
    /// ended: its thread takes one writer at a time.
    @Test func aCodexRestartWaitsForTheAgentBeforeToEnd() async throws {
        server.nativeWrappers.releaseGrace = .seconds(30)
        let stream = WrapperStream()
        let record = server.takeDriven(SessionInfo(id: "s-codex", agent: .codex, cwd: root.path, title: "Codex", created: 0), process: stream)
        record.move = AgentJobMove(session: "s-codex", title: "Codex", resume: "t-1", cwd: root.path, runsOn: NativeWrappers.runsOn)
        server.startAgent(record)
        #expect(hosting.agents.count == 1)
        dial("s-codex")
        server.restartAgent(record)
        try await Task.sleep(for: .milliseconds(200))
        #expect(hosting.agents.count == 1 && record.info.agentState == .starting, "not beside the one before")
        hosting.endLast()
        #expect(await eventually { hosting.agents.count == 2 })
        #expect(hosting.agents.last == record.move?.agent)
    }

    /// The agent before gets nothing once it's told to stop, though it may
    /// take a few seconds to end: what is said, and the inbox, are the next
    /// one's.
    @Test func anAgentToldToStopGetsNothingMore() throws {
        _ = native("s-last", conversation: "c-0")
        let (record, old) = dial("s-last")
        server.handle(.busy(true), from: record)
        server.deliver("before", to: record)
        server.restartAgent(record)
        #expect(old.stopped)
        server.deliver("after", to: record)
        let (from, to) = (RelayEndpoint(server: "v", session: "s-other"), RelayEndpoint(server: "v", session: "s-last"))
        record.mailbox.receive(MailMessage(id: "m-1", from: from, to: to, text: "by mail", sent: 0, state: .delivered, changed: 0))
        let early = server.readInbox(Envelope(type: "agent_ask"), caller: record)
        #expect(early.text?.contains("wait for it") == true && record.mailbox.unread == 1, "nothing read by it")

        let next = dial("s-last").stream
        #expect(old.sent.isEmpty, "\(old.sent)")
        // The mail is a turn of its own; the queue goes over at its end.
        server.handle(.busy(false), from: record)
        let given = next.sent.joined()
        #expect(["before", "after", "by mail"].allSatisfy(given.contains), "\(next.sent)")
    }

    /// A message just sent, and Restart Agent as the agent begins on it:
    /// what it said last, picked up but not yet handled, is not the next
    /// one's. That left the session busy for good, the nudge and all that
    /// was said since waiting for a turn's end that never came.
    @Test(arguments: [true, false]) func whatTheAgentBeforeSaidLastIsNotTheNextOnes(landsBeforeTheNext: Bool) async throws {
        let id = landsBeforeTheNext ? "s-late" : "s-later"
        _ = native(id, conversation: "c-" + id)
        let (record, old) = dial(id)
        // Its listener waits for what it says next.
        try await Task.sleep(for: .milliseconds(50))
        server.deliver("go on", to: record)
        #expect(old.sent == ["go on"] && record.info.busy)

        // With no await between them, the listener has the event and has
        // not handled it as it is told to stop.
        old.says.yield(.busy(true))
        server.restartAgent(record)
        #expect(!record.info.busy && record.info.queued == [VisorServer.restartNudge])
        if landsBeforeTheNext { try await Task.sleep(for: .milliseconds(100)) }
        #expect(!record.info.busy, "nothing runs yet")
        let next = dial(id).stream
        try await Task.sleep(for: .milliseconds(100))
        #expect(next.sent == [VisorServer.restartNudge], "the nudge once: \(next.sent), queued \(record.info.queued)")
        #expect(record.info.queued.isEmpty)
        next.says.yield(.busy(false))
        #expect(await eventually { !record.info.busy })
        server.deliver("what is the status?", to: record)
        #expect(next.sent.last == "what is the status?", "\(next.sent), queued \(record.info.queued)")
    }

    private func mail(_ text: String, _ id: String, to record: SessionRecord) {
        let from = RelayEndpoint(server: "v", serverName: "Studio", session: "s-sender", sessionName: "Sender")
        _ = server.mail(text, from: from, to: record, messageID: id, here: false)
    }

    /// A message handed to an agent that was restarted, or stopped, before
    /// it wrote it down: not said to be on its way under each later turn,
    /// and the session says once whose it was.
    @Test(arguments: [true, false]) func whatARestartedAgentNeverWroteIsNotShownAgain(restarted: Bool) async throws {
        let grace = VisorServer.untakenGrace
        VisorServer.untakenGrace = .milliseconds(50)
        defer { VisorServer.untakenGrace = grace }
        let id = restarted ? "s-untaken" : "s-untaken-stop"
        let record = native(id, conversation: "c-" + id)
        mail("The handoff is complete", "m-7", to: record)
        #expect(record.info.busy && record.info.delivered.count == 1, "on its way to the agent")

        if restarted {
            server.restartAgent(record)
        } else {
            server.stopAgent(record)
            server.startAgent(record)
        }
        #expect(await eventually { record.notice?.contains("a message from “Sender”: ask it to read it again") == true }, "\(record.notice ?? "none")")
        dial(id)
        server.handle(.busy(false), from: record)
        server.deliver("what is the status?", to: record)
        #expect(record.info.busy)
        #expect(record.info.delivered.contains("what is the status?"))
        #expect(!record.info.delivered.contains { $0.contains("The handoff is complete") }, "\(record.info.delivered)")
        #expect(!record.unwritten.contains { $0.text.contains("The handoff is complete") })
    }

    /// A message the log wasn't seen to write is let go of once the agent
    /// has been idle a while on end and has begun all it was sent; never
    /// one it hasn't, nor before; and one lost with its connection is said.
    @Test func whatAnIdleAgentHasIsNoLongerOnItsWay() async throws {
        let grace = VisorServer.untakenGrace
        VisorServer.untakenGrace = .milliseconds(40)
        defer { VisorServer.untakenGrace = grace }
        _ = native("s-idle", conversation: "c-idle")
        let (record, stream) = dial("s-idle")
        func turn(_ text: String) { server.deliver(text, to: record); server.handle(.busy(true), from: record); server.handle(.busy(false), from: record) }

        // Idle, but it hasn't begun it (or can't say): kept, and shown in its next turn.
        turn("one")
        try await Task.sleep(for: .milliseconds(400))
        #expect(record.unwritten.map(\.text) == ["one"])
        server.handle(.busy(true), from: record)
        #expect(record.info.delivered == ["one"])

        // It has it now, but works again before the time is up: kept until it's idle for as long.
        stream.lost = []
        server.handle(.busy(false), from: record)
        server.handle(.busy(true), from: record)
        try await Task.sleep(for: .milliseconds(400))
        #expect(record.unwritten.map(\.text) == ["one"], "its idleness was broken")
        server.handle(.busy(false), from: record)
        #expect(await eventually { record.unwritten.isEmpty })
        #expect(record.notice == nil, "it has it: nothing to say")
        server.handle(.busy(true), from: record)
        #expect(record.info.delivered.isEmpty)
        server.handle(.busy(false), from: record)

        stream.lost = ["two"]
        turn("two")
        #expect(await eventually { record.notice != nil })
        #expect(record.notice == "The connection to the agent dropped, and it may not have “two”: say it again if it doesn't answer.")
        #expect(record.unwritten.isEmpty)
    }

    /// Mail that waited during a restart and was then read with read_inbox:
    /// no turn of it, and no row under what is said next.
    @Test func mailReadFromTheInboxAfterARestartIsNotShownAgain() throws {
        let record = native("s-mail", conversation: "c-8")
        server.handle(.busy(true), from: record)
        mail("The handoff is complete", "m-8", to: record)
        #expect(record.info.queued.count == 1)
        // Restarted for its settings, say: a nudge first, then the mail, in
        // a turn it is stopped in; read_inbox gives what is unread.
        server.restartAgent(record)
        let next = dial("s-mail").stream
        server.handle(.busy(true), from: record)
        mail("And the notes", "m-9", to: record)
        let read = server.readInbox(Envelope(type: "agent_ask"), caller: record)
        #expect(read.text?.contains("And the notes") == true)
        #expect(record.info.queued.isEmpty, "read, so not handed over too")
        #expect(next.sent.joined().components(separatedBy: "The handoff is complete").count == 2, "the first once, with the nudge: \(next.sent)")
        // Its log writes that turn; then the person says something.
        _ = record.take(fileRow: TranscriptEntry(id: "u-1", role: .user, text: try #require(next.sent.first)))
        server.handle(.busy(false), from: record)
        server.deliver("what is the status?", to: record)
        #expect(record.info.delivered == ["what is the status?"])
    }

    /// The notice's words: the person's to say again, mail to read again,
    /// nothing of the server's own or of a command.
    @Test func whatWasNotTakenIsNamedByWhoSaidIt() {
        let message = MailMessage(id: "m", from: RelayEndpoint(server: "v", serverName: "Studio", session: "s", sessionName: "Sender"),
                                  to: RelayEndpoint(server: "v", session: "t"), text: "one\n\n---\n\ntwo", sent: 0, state: .read, changed: 0)
        let turn = [VisorServer.restartNudge, "ship it", Mailbox.turn(of: message)].joined(separator: SessionRecord.joinedSeparator)
        #expect(VisorServer.untakenNotice([turn], inbox: [message])
            == "The agent ended before it took “ship it”: say it again. "
            + "The agent ended before it took a message from “Sender”: ask it to read it again in its inbox.")
        #expect(VisorServer.untakenNotice([VisorServer.restartNudge, "/goal ship it"], inbox: [message]) == nil)
    }

    /// A wrapper that ends while its agent works and a message waits: one
    /// agent in its place, the message still waiting for it.
    @Test func aWrapperThatEndsWithAMessageWaitingIsReplacedByOne() async throws {
        let record = native("s-ended", conversation: "c-2")
        let agent = try #require(record.move?.agent)
        server.handle(.busy(true), from: record)
        server.deliver("waiting", to: record)
        server.nativeWrapperEnded(agent, status: 1)
        #expect(await eventually { self.hosting.agents.count > 1 })
        // Past the pause a second start would have come after.
        try await Task.sleep(for: .milliseconds(1500))
        #expect(hosting.agents.count == 2, "\(hosting.agents)")
        #expect(hosting.agents.last == record.move?.agent)
        #expect(record.info.queued == ["waiting"])
    }

    /// One that ended at work: its next agent is told, and why, ahead of
    /// what waits. Held after quick ends, the one Start Agent starts is.
    @Test func aWrapperThatEndsAtWorkHasItsNextAgentTold() async throws {
        let record = native("s-cut", conversation: "c-6")
        func endAtWork() throws {
            let process = try #require(record.process as? WrapperStream)
            process.heardWorking = true
            process.cutOffWhy = "status 137."
            server.nativeWrapperEnded(try #require(record.move?.agent), status: 1)
        }
        server.handle(.busy(true), from: record)
        server.deliver("waiting", to: record)
        try endAtWork()
        #expect(record.info.queued == [VisorServer.endedNudge("status 137."), "waiting"], "\(record.info.queued)")
        #expect(await eventually { self.hosting.agents.count == 2 })

        record.info.queued = []
        server.nativeWrappers.quickEnds["s-cut"] = NativeWrappers.quickEndsAllowed - 1
        try endAtWork()
        #expect(record.info.agentState == .stopped && record.info.queued.isEmpty, "\(record.info.queued)")
        server.startAgent(record)
        #expect(record.info.queued == [VisorServer.endedNudge("status 137.")], "\(record.info.queued)")
    }

    /// The third quick end in a row stops the session, with a message
    /// waiting too: that starts nothing.
    @Test func aSessionHeldAfterQuickEndsStaysStopped() throws {
        let record = native("s-held", conversation: "c-3")
        server.nativeWrappers.quickEnds["s-held"] = NativeWrappers.quickEndsAllowed - 1
        server.handle(.busy(true), from: record)
        server.deliver("waiting", to: record)
        server.nativeWrapperEnded(try #require(record.move?.agent), status: 1)
        #expect(record.info.agentState == .stopped)
        #expect(hosting.agents.count == 1, "\(hosting.agents)")
        #expect(record.info.queued == ["waiting"], "for Start Agent")
    }

    /// Stop Agent during the pause before an ended agent's next start.
    @Test func anAgentStoppedBeforeItsDelayedStartIsNotStarted() async throws {
        let record = native("s-stopped", conversation: "c-4")
        server.nativeWrapperEnded(try #require(record.move?.agent), status: 1)
        #expect(record.info.agentState == .starting && hosting.agents.count == 1)
        server.stopAgent(record)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(record.info.agentState == .stopped)
        #expect(hosting.agents.count == 1, "nothing started after the stop: \(hosting.agents)")
    }

    /// Whatever asks for it, a session whose agent runs is started no
    /// other, and the log says so.
    @Test func aSecondStartIsRefusedAndLogged() throws {
        let record = native("s-twice", conversation: "c-5")
        #expect(server.startNativeWrapper(record), "its agent runs")
        #expect(hosting.agents.count == 1)
        #expect(record.info.agentState == .running, "and works on")
        #expect(logged.lines.withLock { $0.contains { $0.contains("already runs (pid") } })
    }

    /// Nor is a second session's agent started on a conversation another's
    /// works in; a fork of it, which copies it, is.
    @Test func aConversationAnotherSessionsAgentWorksInIsNotStarted() throws {
        _ = native("s-one", conversation: "c-6")
        let other = dial("s-other").record
        other.move = AgentJobMove(session: "s-other", title: "s-other", resume: "c-6", cwd: root.path, runsOn: NativeWrappers.runsOn)
        server.startAgent(other)
        #expect(hosting.agents.count == 1)
        #expect(other.info.agentState == .stopped)
        #expect(other.notice?.contains("is working in the same conversation") == true)

        server.stopAgent(try #require(server.session("s-one")))
        server.startAgent(other)
        #expect(hosting.agents.count == 2, "once that one is stopped, it may")
    }
}
}

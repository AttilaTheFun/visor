// What waits while the agent works goes over when its turn ends: the
// messages in front joined into one turn, oldest first, each as it was
// written, so the agent answers them together; a slash command (`/goal
// clear`) on its own, still a command. A turn is never stopped to reach the
// next (a stop ends the agent's running tools, its background subagents'
// too). Clearing the goal while the agent works toward it stops the turn
// and goes first.

import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

/// An agent that writes down what it is sent and when it is stopped.
@MainActor
private final class ScriptedAgent: AgentProcess {
    let events: AsyncStream<AgentEvent>
    private let emit: AsyncStream<AgentEvent>.Continuation
    var skipPermissions = true
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }
    /// What it was sent, with "stop" where a turn was interrupted.
    var said: [String] = []
    /// Words it takes as a command of its own, with no turn (Codex's /goal).
    var commands: Set<String> = []

    init() { (events, emit) = AsyncStream.makeStream() }

    func send(_ text: String) throws { said.append(text) }
    func start() throws {}
    func startsTurn(_ text: String) -> Bool { !commands.contains(text) }
    func interrupt() { said.append("stop") }
    func stop() {}
    func end(within deadline: Duration) async {}
}

extension ServerTests {
@Suite @MainActor final class QueuedMessagesTests {
    private var server: VisorServer!

    init() async throws {
        TestPlatform.install()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-queue-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: 7983)
    }

    isolated deinit {
        server.stop()
    }

    private func working(_ agent: ScriptedAgent) -> SessionRecord {
        let record = SessionRecord(info: SessionInfo(id: "q", agent: .claude, cwd: "/tmp", title: "q", created: 0), process: agent)
        server.sessions = [record]
        server.handle(.busy(true), from: record)
        return record
    }

    @Test func testQueuedMessagesGoOverOneTurnAtATimeNeverStopped() {
        let agent = ScriptedAgent()
        let record = working(agent)
        for text in ["Check the logs", "/compact", "Then summarize"] { server.deliver(text, to: record) }
        #expect(record.info.queued == ["Check the logs", "/compact", "Then summarize"], "held while it works")
        #expect(agent.said.isEmpty)

        // The turn ends (or Send Now stops it): the first goes, and its turn
        // runs, though more wait.
        server.handle(.busy(false), from: record)
        #expect(agent.said == ["Check the logs"], "never stopped to reach the next")
        #expect(record.info.queued == ["/compact", "Then summarize"])

        // Its turn ends: the command goes on its own.
        server.handle(.busy(false), from: record)
        #expect(agent.said == ["Check the logs", "/compact"])

        // The last goes, and is answered.
        server.handle(.busy(false), from: record)
        #expect(agent.said == ["Check the logs", "/compact", "Then summarize"])
        #expect(record.info.queued.isEmpty)
        #expect(record.info.busy, "the last message's turn runs")
        server.handle(.busy(false), from: record)
        #expect(agent.said.last == "Then summarize", "nothing more")
    }

    /// A Codex command to a driven Codex (its wrapper runs it): no turn of
    /// its own, so the session isn't busy and what follows isn't held; its
    /// row written here, as no log of Codex's writes it, with a goal's card
    /// under a `/goal`; and the session's goal taken from it.
    @Test func testACodexCommandToADrivenCodexIsNoTurnAndHasItsRow() {
        let agent = ScriptedAgent()
        let record = server.takeDriven(SessionInfo(id: "codex-goal", agent: .codex, cwd: "/tmp", title: "Codex", created: 0), process: agent)
        record.info.busy = false
        server.deliver("/goal Ship M1", to: record)
        #expect(agent.said == ["/goal Ship M1"], "to its wrapper, which runs it")
        #expect(!record.info.busy && !record.sending, "no turn of its own")
        let rows = record.entries.suffix(2)
        #expect(rows.first?.role == .user && rows.first?.text == "/goal Ship M1")
        #expect(rows.last?.toolName == "goal" && rows.last?.text == "Ship M1")
        #expect(record.info.goal == "Ship M1", "\(record.info.goal ?? "none")")
        server.deliver("And the docs", to: record)
        #expect(agent.said == ["/goal Ship M1", "And the docs"], "not held behind it")
    }

    @Test func testClearingTheGoalStopsTheTurnAndGoesFirst() {
        let agent = ScriptedAgent()
        let record = working(agent)
        server.deliver("Also update the docs", to: record)
        #expect(agent.said.isEmpty, "a message waits; typing never interrupts")
        server.deliver("/goal clear", to: record)
        #expect(record.info.queued == ["/goal clear", "Also update the docs"], "ahead of what waits")
        #expect(agent.said == ["stop"], "the goal's turn is stopped now")
        server.handle(.busy(false), from: record)
        #expect(agent.said == ["stop", "/goal clear"], "the clearing itself isn't stopped")
        server.handle(.busy(false), from: record)
        #expect(agent.said == ["stop", "/goal clear", "Also update the docs"])
        #expect(SessionRecord.clearsGoal(" /goal clear\n"))
        #expect(!SessionRecord.clearsGoal("/goal clearly better"))
    }

    /// A session held while the agent before it goes keeps its queue, and
    /// nothing goes round: after a restart this was a loop that put each
    /// message back and saved the sessions file without end.
    @Test func testAHeldSessionKeepsItsQueueUntilReleased() {
        let agent = ScriptedAgent()
        let record = working(agent)
        for text in ["One", "/compact", "Two"] { server.deliver(text, to: record) }
        server.handle(.busy(false), from: record)
        #expect(agent.said == ["One"])
        record.held = true
        server.handle(.busy(false), from: record)
        server.deliverQueued(record)
        server.resumePending()
        #expect(agent.said == ["One"], "nothing goes while held")
        #expect(record.info.queued == ["/compact", "Two"], "and nothing is lost or repeated")
        server.release(record)
        #expect(agent.said == ["One", "/compact"])
        #expect(record.info.queued == ["Two"], "behind the command, for the turn after it")
        server.handle(.busy(false), from: record)
        #expect(agent.said == ["One", "/compact", "Two"])
        #expect(record.info.queued.isEmpty)
    }

    /// Several waiting at a turn's end go over as one turn, oldest first,
    /// each as written (mail with its own header), with their pictures, and
    /// never a stop; a command after them waits for the next turn. The turn
    /// is the person's when any of it is.
    @Test func testMessagesWaitingTogetherAreOneTurnInTheirOrder() {
        let agent = ScriptedAgent()
        let record = working(agent)
        let mail = "@@from Manager on the Studio\n\nThe run is cancelled."
        server.deliver(mail, to: record, origin: .mail)
        server.deliver("Our messages crossed: not newest-per-module.", to: record, origin: .mail)
        server.deliver("Also check the docs", to: record, images: ["/tmp/shot.png"])
        server.deliver("/compact", to: record)
        server.handle(.busy(false), from: record)
        let joined = [mail, "Our messages crossed: not newest-per-module.", "Also check the docs"]
            .joined(separator: SessionRecord.joinedSeparator)
        #expect(agent.said.count == 1 && agent.said[0].hasPrefix(joined), "one turn, oldest first: \(agent.said)")
        #expect(agent.said[0].contains("/tmp/shot.png"), "with its picture")
        #expect(!agent.said.contains("stop"), "never a stop")
        #expect(record.info.turnOrigin == .user, "the person's, since some of it is")
        #expect(record.info.queued == ["/compact"], "the command waits for its own turn")
        server.handle(.busy(false), from: record)
        #expect(agent.said.last == "/compact")
    }

    @Test func testOneQueuedMessageIsSimplySent() {
        let agent = ScriptedAgent()
        let record = working(agent)
        server.deliver("/compact", to: record)
        server.handle(.busy(false), from: record)
        #expect(agent.said == ["/compact"])
    }

    @Test func testACommandThatStartsNoTurnIsFollowedAtOnce() {
        let agent = ScriptedAgent()
        agent.commands = ["/goal Ship it"]
        let record = working(agent)
        for text in ["/goal Ship it", "What's left?"] { server.deliver(text, to: record) }
        server.handle(.busy(false), from: record)
        // No turn to stop after the command: the next goes straight after it.
        #expect(agent.said == ["/goal Ship it", "What's left?"])
        #expect(record.info.queued.isEmpty)
    }
}
}

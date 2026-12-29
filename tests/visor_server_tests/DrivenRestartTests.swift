// Sessions moved to runners (driven) stay where they run (visor#424): a
// relaunch or a quit leaves their runners' agents working; a restart reads
// them back as driven, with their moves, and hands those to the dispatcher;
// Start, Stop and Restart Agent act on the runner, never starting an agent
// here; and a move clears the notice an earlier one left.

import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

/// A runner's agent as the server holds it (VisorDriver's DrivenProcess in
/// the app): told to stop or end, and nothing else.
@MainActor
private final class RunnerAgent: AgentProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = true
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }
    private(set) var stopped = false
    private(set) var ended = false
    private(set) var started = false

    init() { (events, _) = AsyncStream.makeStream() }

    func send(_ text: String) throws {}
    func start() throws { started = true }
    func interrupt() {}
    func stop() { stopped = true }
    func end(within deadline: Duration) async { ended = true }
}

/// An agent of this computer's with a conversation, for a session about to
/// move.
@MainActor
private final class NativeAgent: AgentProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = false
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { "c-native" }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }

    init() { (events, _) = AsyncStream.makeStream() }

    func send(_ text: String) throws {}
    func start() throws {}
    func interrupt() {}
    func stop() {}
    func end(within deadline: Duration) async {}
}

/// The dispatcher as the server sees it: what it was asked.
@MainActor
private final class Jobs: AgentJobQueue {
    var queued: [AgentJobMove] = []
    var stopped: [String] = []
    var forgotten: [String] = []
    var adopted: [AgentJobMove] = []
    var expected: Set<String> = []
    var keptMoves: [String: AgentJobMove] = [:]

    func queueStart(_ request: Envelope) -> Result<String, AgentJobRefusal> { .failure(AgentJobRefusal("not here")) }

    func queueResume(_ move: AgentJobMove) -> Result<String, AgentJobRefusal> {
        queued.append(move)
        return .success(move.session)
    }

    func forget(session: String) { forgotten.append(session) }
    func stopJobs(of session: String) { stopped.append(session) }

    func adopt(_ moves: [AgentJobMove], expected: Set<String>) {
        adopted += moves
        self.expected.formUnion(expected)
    }

    func kept(session: String) -> AgentJobMove? { keptMoves[session] }
}

extension ServerTests {
@Suite @MainActor final class DrivenRestartTests {
    private var server: VisorServer!
    private var root: URL!

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-driven-restart-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: 7993)
    }

    isolated deinit {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func move(_ session: String, agent: String = "a-1") -> AgentJobMove {
        AgentJobMove(agent: agent, session: session, title: "Moved", resume: "c-1", cwd: "/Users/a/Developer",
                     sources: [AgentJobSource(repository: "https://github.com/o/r.git", ref: "main", name: "r")],
                     runsOn: "container", workingDirectory: "/Volumes/Sessions/claude/\(agent)", conversation: "c-2")
    }

    /// A driven session, its runner's agent `runner`, its move `move`.
    @discardableResult
    private func driven(_ id: String, runner: RunnerAgent, move: AgentJobMove? = nil) -> SessionRecord {
        let record = server.takeDriven(SessionInfo(id: id, agent: .claude, cwd: "/Volumes/Sessions/claude/a-1", title: "Moved", created: 0),
                                       process: runner)
        record.move = move ?? self.move(id)
        return record
    }

    @Test func aRelaunchOrAQuitLeavesDrivenSessionsRunning() async {
        let runner = RunnerAgent()
        driven("d1", runner: runner)
        await server.leaveAgents()
        #expect(!runner.stopped && !runner.ended, "a relaunch leaves the runner's agent working")
        await server.endAll()
        #expect(!runner.stopped && !runner.ended, "so does a quit")
    }

    @Test func aRestartReadsDrivenSessionsBackWithTheirMovesAndStartsNothingHere() throws {
        let record = driven("d2", runner: RunnerAgent())
        record.interrupted = true
        server.saveArchiveNow()
        server.stop()

        let again = VisorServer(port: 7994)
        defer { again.stop() }
        let back = try #require(again.session("d2"))
        #expect(back.driven, "kept as driven (visor#424: it came back as this computer's)")
        #expect(back.move == move("d2"))
        #expect(back.process is AwaitingDriverProcess, "no agent of this computer's until the driver is there")
        #expect(throws: (any Error).self) { try back.process.send("hello") }
        #expect(!again.pendingResumes.contains("d2"), "its runner's agent carried on: no nudge")

        let jobs = Jobs()
        again.jobs = jobs
        again.drivenProcess = { _ in RunnerAgent() }
        again.takeUpDrivenSessions()
        #expect(back.process is RunnerAgent)
        #expect(jobs.adopted == [move("d2")], "the dispatcher is given the move, jobs.json or not")
        #expect(jobs.expected == ["a-1"], "and expects its agent back")
    }

    /// A session between turns whose agent had a command running in the
    /// background (a CI watch) when the server stopped: the restart ends
    /// that command, and Claude Code says only "stopped" of it, starting no
    /// turn (12 Dec 2026: four container sessions waited 13 hours after an
    /// update). It is owed a nudge naming what stopped, as one cut off
    /// mid-turn is owed the resume nudge; its task list is no process. A
    /// runner's agent carried on, its background with it: nothing owed.
    @Test func aSessionWhoseBackgroundARestartStoppedIsToldSo() throws {
        let host = SessionRecord(info: SessionInfo(id: "h1", agent: .claude, cwd: "/tmp", title: "Watching", created: 0), process: RunnerAgent())
        host.info.background = [StatusItem(id: "b1", kind: .shell, label: "gh run watch 123", running: true),
                                StatusItem(id: "b2", kind: .tasks, label: "Tasks", running: true),
                                StatusItem(id: "b3", kind: .shell, label: "an ended one", running: false)]
        server.sessions.append(host)
        let runner = driven("d9", runner: RunnerAgent())
        runner.info.background = [StatusItem(id: "b4", kind: .monitor, label: "tail the log", running: true)]
        server.saveArchiveNow()
        server.stop()

        let again = VisorServer(port: 7995)
        defer { again.stop() }
        let back = try #require(again.session("h1"))
        #expect(back.info.background.isEmpty, "what ran went with the agent")
        #expect(back.lostBackground == ["gh run watch 123"], "the running shell, not the task list or an ended one")
        #expect(again.pendingResumes.contains("h1"), "not mid-turn, but owed a turn all the same")
        let nudge = try #require(back.owedNudge)
        #expect(nudge.contains("gh run watch 123") && nudge.contains("restarted"), "\(nudge)")
        #expect(nudge != VisorServer.resumeNudge)
        back.interrupted = true
        let both = try #require(back.owedNudge)
        #expect(both.hasPrefix(VisorServer.resumeNudge) && both.contains("- gh run watch 123"), "a turn cut short first, then what it lost: \(both)")
        back.nudged()
        #expect(back.owedNudge == nil && back.lostBackground.isEmpty && !back.interrupted)

        let carriedOn = try #require(again.session("d9"))
        #expect(!again.pendingResumes.contains("d9"))
        again.jobs = Jobs()
        again.drivenProcess = { _ in RunnerAgent() }
        again.takeUpDrivenSessions()
        #expect(carriedOn.lostBackground.isEmpty && carriedOn.owedNudge == nil, "its runner's agent, and its monitor, carried on")
    }

    /// The nudge names at most ten, and says how many more.
    @Test func theBackgroundNudgeNamesTenAtMost() {
        let words = VisorServer.backgroundNudge((1...12).map { "job \($0)" })
        #expect(words.contains("- job 10") && !words.contains("- job 11") && words.contains("and 2 more"))
    }

    @Test func aDrivenSessionWithoutAMoveTakesTheDispatchersOrSaysItIsUnknown() {
        let jobs = Jobs()
        server.jobs = jobs
        server.drivenProcess = { _ in RunnerAgent() }
        let known = server.takeDriven(SessionInfo(id: "d3", agent: .claude, cwd: "/tmp", title: "Known", created: 0), process: RunnerAgent())
        let unknown = server.takeDriven(SessionInfo(id: "d4", agent: .claude, cwd: "/tmp", title: "Unknown", created: 0), process: RunnerAgent())
        jobs.keptMoves["d3"] = move("d3", agent: "a-3")
        server.takeUpDrivenSessions()
        #expect(known.move == move("d3", agent: "a-3"))
        #expect(unknown.move == nil)
        #expect(unknown.notice?.hasPrefix("Visor doesn't know which runner's agent carries this session on.") == true)
        #expect(unknown.driven, "still driven: never quietly this computer's")
    }

    /// A move kept by the dispatcher (its jobs file) that names one of this
    /// computer's own containers is never taken as the session's: it would
    /// place it there with no approval. And a client's move to a runner
    /// naming one is refused, as is a runner token by that name.
    @Test func aMoveNamingThisComputersContainersIsNeverTakenFromOutside() async throws {
        let jobs = Jobs()
        server.jobs = jobs
        server.drivenProcess = { _ in RunnerAgent() }
        let record = server.takeDriven(SessionInfo(id: "d9", agent: .claude, cwd: "/tmp", title: "Kept", created: 0), process: RunnerAgent())
        var kept = move("d9", agent: "a-9")
        kept.runsOn = "visor-admin"
        jobs.keptMoves["d9"] = kept
        server.takeUpDrivenSessions()
        #expect(record.move == nil && server.container(of: record) == nil && record.info.adminContainer == nil, "not placed by a jobs file")
        let native = server.takeDriven(SessionInfo(id: "d10", agent: .claude, cwd: "/tmp", title: "Here", created: 0), process: RunnerAgent())
        native.driven = false
        for name in ["visor-admin", " Visor-Sessions"] {
            guard case .failure(let refusal) = await server.moveToRunner("d10", runsOn: name) else { Issue.record("\(name) taken"); continue }
            #expect(refusal.reason.contains("one of this computer's own containers"))
        }
        #expect(jobs.queued.isEmpty)
        #expect(RunnerTokens.problem(withName: "visor-admin") != nil && RunnerTokens.problem(withName: "the-mini") == nil)
    }

    /// The live pilot of 16 Nov: Stop Agent, then Start Agent, on a moved
    /// session started a native claude on the Mac, on a fresh conversation.
    @Test func stopThenStartAgentOnADrivenSessionQueuesAResumeJobAndStartsNothingHere() throws {
        let jobs = Jobs()
        server.jobs = jobs
        server.drivenProcess = { _ in RunnerAgent() }
        let runner = RunnerAgent()
        let record = driven("d5", runner: runner)

        server.stopAgent(record)
        #expect(runner.stopped, "the runner's agent is told to stop")
        #expect(jobs.stopped == ["d5"], "and its job let go")
        #expect(record.info.agentState == .stopped)
        #expect(record.driven)
        #expect(record.process is RunnerAgent && record.process !== runner, "a fresh driven process: the stop isn't held for the next agent")

        server.startAgent(record)
        #expect(record.driven, "still driven")
        #expect(record.process is RunnerAgent, "no agent of this computer's")
        #expect(!(record.process as? RunnerAgent)!.started)
        let job = try #require(jobs.queued.last)
        #expect(jobs.queued.count == 1)
        #expect(job.session == "d5")
        #expect(job.resumeOnRunner == "c-2", "its runner's own conversation")
        #expect(job.workingDirectory == "/Volumes/Sessions/claude/a-1", "in the folder it worked in there")
        #expect(job.runsOn == "container")
        #expect(job.resume == "c-1" && job.cwd == "/Users/a/Developer", "its conversation and folder here kept")
        #expect(!job.agent.isEmpty && job.agent != "a-1", "a new agent: the last may still be on its way out")
        #expect(record.move == job)
        #expect(record.info.agentState == .starting)

        server.restartAgent(record)
        #expect(jobs.queued.count == 2, "Restart Agent queues a resume job too")
        #expect(record.driven)
        #expect(!server.carriesDriven("d5", agent: job.agent), "the agent before isn't the session's any more")
        #expect(server.carriesDriven("d5", agent: jobs.queued[1].agent.uppercased()))
    }

    /// A message waiting while a driven session is restarted waits for its
    /// next agent, behind the nudge, and only one is asked for.
    @Test func aRestartWithAMessageWaitingKeepsItForTheNextAgent() {
        let jobs = Jobs()
        server.jobs = jobs
        server.drivenProcess = { _ in RunnerAgent() }
        let record = driven("d9", runner: RunnerAgent())
        server.handle(.busy(true), from: record)
        server.deliver("waiting", to: record)
        server.restartAgent(record)
        #expect(jobs.queued.count == 1)
        #expect(record.info.agentState == .starting && !record.info.busy)
        #expect(record.info.queued == [VisorServer.restartNudge, "waiting"], "\(record.info.queued)")
    }

    @Test func aDrivenSessionWhoseConversationIsUnknownIsNotStartedHere() {
        server.jobs = Jobs()
        server.drivenProcess = { _ in RunnerAgent() }
        let record = server.takeDriven(SessionInfo(id: "d6", agent: .claude, cwd: "/tmp", title: "Lost", created: 0), process: RunnerAgent())
        server.startAgent(record)
        #expect(record.driven)
        #expect(record.process is RunnerAgent)
        #expect(record.notice?.contains("isn't known here") == true)
    }

    @Test func aMoveToARunnerClearsTheNoticeAndKeepsTheMoveOnTheSession() async throws {
        let jobs = Jobs()
        server.jobs = jobs
        server.drivenProcess = { _ in RunnerAgent() }
        let cwd = root.appendingPathComponent("work").path
        try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        let record = server.takeDriven(SessionInfo(id: "n1", agent: .claude, cwd: cwd, title: "Here", created: 0), process: NativeAgent())
        record.driven = false
        record.process = NativeAgent()
        record.notice = "Back on this computer: its runner's agent ended 3 times without starting"
        let result = await server.moveToRunner("n1", runsOn: "container")
        if case .failure(let refusal) = result { Issue.record("refused: \(refusal.reason)") }
        #expect(record.notice == nil, "a stale notice misled visor#424")
        #expect(record.driven)
        let job = try #require(jobs.queued.first)
        #expect(!job.agent.isEmpty)
        #expect(job.resume == "c-native")
        #expect(record.move == job)
    }

    @Test func aMoveBackIsDatedAndForgetsTheMove() {
        let record = driven("d7", runner: RunnerAgent())
        _ = server.moveBack("d7", resume: "c-1", cwd: "/tmp", why: "test")
        #expect(record.move == nil)
        // Its runner's agent had begun there, and its wrapper can't hand
        // back: the notice says its turns there weren't returned.
        #expect(record.notice?.hasPrefix("Back on this computer: test. Its turns on the runner weren't returned (") == true)
        #expect(record.notice?.hasSuffix(" UTC)") == true)
    }
}
}

// Claude Code and Codex updated in the Sessions container
// (VisorServer+ContainerPrograms), with a container that has what it's told
// to have and agents that only say what a wrapper would: the newest version
// installed by a click alone, the way back, and the idle agents started
// again one at a time once the version has done a whole turn.

import Foundation
import Synchronization
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

/// The Sessions container's programs. An agent started in it runs the
/// version in use then.
private final class ProgramContainer: SessionsContainer {
    struct State {
        var programs = ["claude": AgentPrograms(image: "2.1.356", fetched: [], chosen: nil), "codex": AgentPrograms(image: "0.180.0", fetched: [], chosen: nil)]
        var newest = "2.1.400"
        var lookedUp = 0
        var refusal: String?
        var started: [ContainerAgent] = []
    }

    let state = Mutex(State())
    let standing = Mutex(ContainerStatus(state: .running, enabled: true, canRun: true, since: 1))
    let sessions: String
    /// Told of each agent started: its wrapper dials in.
    let onStart: @MainActor @Sendable (ContainerAgent) -> Void

    init(sessions: String, onStart: @escaping @MainActor @Sendable (ContainerAgent) -> Void) {
        self.sessions = sessions
        self.onStart = onStart
    }

    func status() async -> ContainerStatus { standing.withLock { $0 } }
    func start() async -> ContainerStatus { await status() }
    func stop() async -> ContainerStatus { await status() }
    func restart() async -> ContainerStatus { await status() }
    var sharedFolders: [String] { [sessions] }
    func loopbackPortIsFree(_ port: Int) -> Bool { true }

    /// The choice, as the engine resolves it.
    @MainActor func settingsChanged(_ settings: ServerSettings) {
        state.withLock { state in
            for (program, choice) in settings.container?.agentPrograms ?? [:] {
                let there = state.programs[program]?.fetched ?? []
                state.programs[program]?.chosen = choice.version.flatMap { there.contains($0) ? $0 : nil }
            }
        }
    }

    func programs() async -> [String: AgentPrograms] { state.withLock { $0.programs } }

    func newestProgram(_ program: String) async throws -> String {
        state.withLock { state in
            state.lookedUp += 1
            return state.newest
        }
    }

    func fetchProgram(_ program: String, _ version: String) async throws {
        try state.withLock { state in
            if let why = state.refusal { throw Refused(errorDescription: why) }
            state.programs[program]?.fetched.insert(version, at: 0)
        }
    }

    struct Refused: LocalizedError { var errorDescription: String? }

    private final class Run: ContainerAgentRun {
        let ended = AsyncStream<Int32>.makeStream()
        func wait() async -> Int32 {
            for await status in ended.stream { return status }
            return 0
        }
        func signal(_ number: Int32) async {
            ended.continuation.yield(128 + number)
            ended.continuation.finish()
        }
    }

    func startAgent(_ agent: ContainerAgent) async throws -> any ContainerAgentRun {
        state.withLock { $0.started.append(agent) }
        Task { await onStart(agent) }
        return Run()
    }

    func run(_ command: ContainerCommand) async throws -> ContainerCommandOutput {
        guard command.arguments.last == "--version", let program = command.arguments.first, let has = state.withLock({ $0.programs[program] }) else {
            return ContainerCommandOutput(status: 0, text: "", stopped: false)
        }
        return ContainerCommandOutput(status: 0, text: (has.chosen ?? has.image ?? "") + "\n", stopped: false)
    }
}

/// An agent as its wrapper tells of it, which answers a message as the test
/// has it.
@MainActor
private final class Wrapped: HandingBackProcess {
    let events: AsyncStream<AgentEvent>
    private let say: AsyncStream<AgentEvent>.Continuation
    var skipPermissions = true
    var model: String?
    var effort: String?
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var takesHandBack: Bool { true }
    var takesModelLive: Bool { true }
    var idleSaidAt: ContinuousClock.Instant?
    var turnSaidAt: ContinuousClock.Instant?
    var answers: ProgramAnswers
    /// True while its connection has dropped in the middle of a turn.
    var heardWorking = false
    private(set) var sent: [String] = []

    init(_ answers: ProgramAnswers) {
        self.answers = answers
        (events, say) = AsyncStream.makeStream()
    }

    func send(_ text: String) throws {
        sent.append(text)
        turnSaidAt = .now
        say.yield(.busy(true))
        if answers != .nothing { say.yield(.rows([TranscriptEntry(id: UUID().uuidString, role: .assistant, text: "ready")])) }
        if answers == .fails { say.yield(.failure("API Error: 400")) }
        if answers == .noEnd { return }
        idleSaidAt = .now
        say.yield(.busy(false))
    }

    func start() throws {}
    func interrupt() {}
    func stop() {}
    func end(within deadline: Duration) async {}
    func handBack() {}
    func changeModel(_ model: String?, effort: String?) {}
    func setMemoryLimit(_ bytes: UInt64) {}
}

private enum ProgramAnswers { case wholeTurn, nothing, noEnd, fails }

extension ServerTests {
@Suite(.serialized) @MainActor final class ContainerProgramsTests {
    private let root: URL
    private let server: VisorServer
    private var container: ProgramContainer!
    private var answers = ProgramAnswers.wholeTurn
    /// The sessions whose agents, started again, never dial in.
    private var lost: Set<String> = []

    init() throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-programs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: ServerTestCase.freePort())
        server.password = "pw"
        // The container has a Claude sign-in, of no account it names.
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try Data(#"{"claudeAiOauth":{}}"#.utf8).write(to: root.appendingPathComponent(".claude/.credentials.json"))
        server.containerRunner.releaseGrace = .milliseconds(20)
        server.programTrial = (.seconds(5), .seconds(5))
        server.drivenProcess = { [weak self] _ in Wrapped(self?.answers ?? .wholeTurn) }
        container = ProgramContainer(sessions: root.path) { [weak self] agent in
            guard let self, !self.lost.contains(agent.session), let record = self.server.session(agent.session) else { return }
            self.server.takeDriven(record.info, process: record.process)
        }
        server.sessionsContainer = container
    }

    isolated deinit {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func until(_ done: () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    /// A session whose agent runs there, the version it started with known.
    private func running(_ title: String) async throws -> SessionRecord {
        guard case .success(let id) = await server.startSessionInContainer(title: title) else { throw URLError(.unknown) }
        let record = try #require(server.session(id))
        #expect(await until { record.info.agentState == .running && record.move?.agentBinary != nil })
        return record
    }

    private func starts(_ record: SessionRecord) -> Int {
        container.state.withLock { $0.started.filter { $0.session == record.info.id }.count }
    }

    private func ask(_ method: String, _ path: String = "", _ body: String = "", bearer: String = "pw") async -> (status: Int, json: JSONValue) {
        let request = HTTPRequest(method: method, path: "/api/container/programs" + path, headers: ["authorization": "Bearer " + bearer], body: body)
        let answer = await withCheckedContinuation { done in server.route(request) { done.resume(returning: $0) } }
        return (answer.status, parseJSON(answer.body) ?? .null)
    }

    private func claude() async throws -> ContainerAgentProgram {
        try #require(ContainerAgentProgram.list(json: await ask("GET").json)?.first { $0.agent == .claude })
    }

    /// The newest looked up, installed, and in use.
    private func install(_ version: String) async throws {
        container.state.withLock { $0.newest = version }
        server.programLooks = [:]
        _ = await ask("GET")
        #expect(await until { self.server.programLooks[.claude]?.newest == version })
        #expect(await ask("POST", "/claude/install", #"{"text":"\#(version)"}"#).status == 200)
        #expect(await until { self.server.programLooks[.claude]?.installing == nil })
    }

    private func restarted() async -> Bool { await until { self.server.programLooks[.claude]?.restarting == false } }

    @Test func theNewestIsInstalledByAClickAndCanBeGoneBackFrom() async throws {
        let first = try await claude()
        #expect(first.inUse == "2.1.356" && first.tested == "2.1.356" && first.previous == nil)
        #expect(await until { self.server.programLooks[.codex]?.newest != nil })
        #expect(container.state.withLock { $0.programs["claude"]?.fetched } == [], "looked up, never fetched, by itself")
        let looked = container.state.withLock { $0.lookedUp }
        #expect(try await claude().newest == "2.1.400")
        #expect(container.state.withLock { $0.lookedUp } == looked, "once an hour")
        // Only what was shown.
        #expect(await ask("POST", "/claude/install", #"{"text":"2.1.399"}"#).status == 409)
        #expect(await ask("POST", "/claude/install").status == 409)
        #expect(await ask("POST", "/claude/previous").status == 409)

        try await install("2.1.400")
        #expect(try await claude().inUse == "2.1.400")
        #expect(server.settings.container?.agentPrograms["claude"] == AgentProgramChoice(version: "2.1.400"))
        try await install("2.1.401")
        #expect(try await claude().previous == "2.1.400")
        // Back a version, then to the image's: each kept to on purpose.
        #expect(await ask("POST", "/claude/previous").status == 200)
        #expect(server.settings.container?.agentPrograms["claude"] == AgentProgramChoice(version: "2.1.400", previous: "2.1.401", kept: true))
        #expect(await ask("POST", "/claude/image").status == 200)
        let back = try await claude()
        #expect(back.inUse == "2.1.356" && back.programs.chosen == nil && back.previous == "2.1.400")
        // Forward again: the image's newer one would be taken.
        #expect(await ask("POST", "/claude/previous").status == 200)
        #expect(server.settings.container?.agentPrograms["claude"]?.kept == false)
    }

    @Test func oneThatCannotBeInstalledChangesNothingAndSaysWhy() async throws {
        container.state.withLock { $0.refusal = "The registry's signature doesn't hold: nothing was installed." }
        try await install("2.1.400")
        let after = try await claude()
        #expect(after.problem == "Claude Code 2.1.400 wasn't installed. The registry's signature doesn't hold: nothing was installed.")
        #expect(after.inUse == "2.1.356" && server.settings.container?.agentPrograms["claude"] == nil)
    }

    /// No agent's token does any of it, and a stopped container isn't
    /// started for it.
    @Test func onlyAPersonAndOnlyWhileItRuns() async throws {
        let agent = server.agentTokens.mint(.session, session: "A", now: Date())
        for (method, path) in [("GET", ""), ("POST", "/claude/install"), ("POST", "/claude/image"), ("POST", "/claude/restart")] {
            #expect(await ask(method, path, bearer: agent).status == 401, "\(method) \(path)")
        }
        #expect(await ask("POST", "/agy/install").status == 404)
        container.standing.withLock { $0.state = .stopped }
        #expect(await ask("GET").json["programs"].array?.isEmpty == true)
        #expect(await ask("POST", "/claude/restart").status == 409)
    }

    /// Installed: nothing that runs is touched. Asked for: the version does a
    /// whole turn in a session of its own first, then the idle ones start
    /// again, and one at work when its turn ends.
    @Test func theIdleAgentsStartAgainOnceItHasDoneATurn() async throws {
        let idle = try await running("idle"), other = try await running("other"), working = try await running("working")
        server.handle(.busy(true), from: working)
        try await install("2.1.400")
        let before = try await claude()
        #expect(before.idle == 2 && before.working == 1)
        #expect(starts(idle) == 1 && starts(working) == 1, "left alone")

        #expect(await ask("POST", "/claude/restart").status == 200)
        #expect(await restarted())
        let after = try await claude()
        #expect(after.problem == nil && after.idle == 0 && after.working == 1, "\(after)")
        let started = container.state.withLock { $0.started.map(\.session) }
        #expect(started.count == 6 && ![idle, other, working].contains { $0.info.id == started[3] }, "tried first, in a session of its own")
        #expect(!server.sessions.contains { $0.info.title.hasPrefix("Trying") }, "which is gone")
        #expect(starts(idle) == 2 && starts(other) == 2 && starts(working) == 1)
        #expect(idle.notice?.contains("started again, on Claude Code 2.1.400") == true)

        server.handle(.busy(false), from: working)
        #expect(await until { self.starts(working) == 2 && working.move?.agentBinary?.version == "2.1.400" })
        #expect(server.programMoves.isEmpty)
    }

    /// What was said to one at work waits for the agent that comes after it,
    /// and goes over once, in order.
    @Test func whatWaitsAtTheTurnsEndGoesToTheNewAgent() async throws {
        let working = try await running("working")
        let before = try #require(working.process as? Wrapped)
        try await install("2.1.400")
        server.handle(.busy(true), from: working)
        working.enqueue("one")
        working.enqueue("two")
        #expect(await ask("POST", "/claude/restart").status == 200)
        #expect(await restarted())
        #expect(starts(working) == 1 && server.programMoves == [working.info.id])

        server.handle(.busy(false), from: working)
        #expect(await until { self.starts(working) == 2 && working.info.queued.isEmpty && !working.info.busy })
        let after = try #require(working.process as? Wrapped)
        #expect(after !== before && before.sent.isEmpty, "none went to the one that was leaving: \(before.sent)")
        #expect(after.sent.joined(separator: "|").components(separatedBy: "one").count == 2 && after.sent.last?.hasSuffix("two") == true, "\(after.sent)")
    }

    /// A connection that drops ends the turn as the session has it, not the
    /// agent's: that is left to work, and moves at its real end.
    @Test func aConnectionThatDropsDoesNotRestartAnAgentAtWork() async throws {
        let working = try await running("working")
        let process = try #require(working.process as? Wrapped)
        try await install("2.1.400")
        server.handle(.busy(true), from: working)
        #expect(await ask("POST", "/claude/restart").status == 200)
        #expect(await restarted())

        process.heardWorking = true
        server.handle(.busy(false), from: working)
        server.moveMarkedOntoProgram()
        #expect(starts(working) == 1 && working.info.agentState == .running && server.programMoves == [working.info.id], "left alone, still marked")
        // Back, and at work still; then done.
        server.handle(.busy(true), from: working)
        server.moveMarkedOntoProgram()
        #expect(starts(working) == 1)
        process.heardWorking = false
        server.handle(.busy(false), from: working)
        #expect(await until { self.starts(working) == 2 })
    }

    /// Its next agent has the version in use already.
    @Test func oneWhoseAgentEndsAtWorkIsNotStartedAgainTwice() async throws {
        let working = try await running("working")
        try await install("2.1.400")
        server.handle(.busy(true), from: working)
        #expect(await ask("POST", "/claude/restart").status == 200)
        #expect(await restarted())
        #expect(server.programMoves == [working.info.id])

        await server.containerAgentEnded(try #require(working.move?.agent), status: 1)
        #expect(await until { working.info.agentState == .running && working.move?.agentBinary?.version == "2.1.400" })
        #expect(starts(working) == 2)
        server.moveMarkedOntoProgram()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(starts(working) == 2 && server.programMoves.isEmpty)
    }

    /// What went wrong is said on the Mac and in the session itself, which is
    /// all a phone or another Mac has of it.
    @Test(arguments: [(ProgramAnswers.nothing, "it hadn't answered after"), (.noEnd, "it answered, but its turn hadn't ended after"), (.fails, "API Error: 400.")])
    fileprivate func oneThatDoesNoWholeTurnRestartsNoOne(answers: ProgramAnswers, why: String) async throws {
        let idle = try await running("idle")
        try await install("2.1.400")
        self.answers = answers
        server.programTrial.turn = .seconds(1)
        _ = await ask("POST", "/claude/restart")
        #expect(await restarted())
        #expect(starts(idle) == 1)
        let problem = try await claude().problem
        #expect(problem?.hasPrefix("Claude Code 2.1.400 didn't finish a turn when it was tried") == true, "\(problem ?? "")")
        #expect(problem?.hasSuffix("No agent was restarted.") == true)
        #expect(problem?.contains(why) == true, "\(problem ?? "")")
        let trial = try #require(server.sessions.first { $0.info.title == "Trying Claude Code 2.1.400" }, "left to be looked at")
        #expect(trial.notice?.hasPrefix("Visor tried Claude Code 2.1.400 in this session, and it didn't finish a turn: \(why)") == true, "\(trial.notice ?? "")")
        #expect(idle.notice == nil)
        // Settings can open it, as long as it's there and until it's tried again.
        #expect(try await claude().trial == trial.info.id)
        trial.info.archived = true
        #expect(try await claude().trial == nil)
        trial.info.archived = false
        self.answers = .wholeTurn
        server.programTrial.turn = .seconds(5)
        _ = await ask("POST", "/claude/restart")
        #expect(await restarted())
        let after = try await claude()
        #expect(after.problem == nil && after.trial == nil && starts(idle) == 2, "\(after)")
    }

    @Test func theFirstThatDoesNotComeBackStopsTheRest() async throws {
        let first = try await running("first"), second = try await running("second")
        try await install("2.1.400")
        lost = [first.info.id]
        server.programTrial.start = .milliseconds(500)
        _ = await ask("POST", "/claude/restart")
        #expect(await restarted())
        #expect(starts(second) == 1)
        #expect(try await claude().problem?.contains("The agent of “first” didn't start on Claude Code 2.1.400") == true)
    }

    @Test func aProgramIsTheSameOnTheWire() {
        var program = ContainerAgentProgram(agent: .codex, programs: AgentPrograms(image: "0.180.0", fetched: ["0.182.0", "0.181.0"], chosen: "0.182.0"), tested: "0.180.0")
        #expect(ContainerAgentProgram(json: program.json) == program)
        program.previous = "0.181.0"
        program.newest = "0.183.0"
        program.installing = "0.183.0"
        program.restarting = true
        (program.idle, program.working, program.problem, program.trial) = (2, 1, "no", "A")
        #expect(ContainerAgentProgram(json: program.json) == program)
    }
}
}

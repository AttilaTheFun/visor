// A native session's agent moved onto the shipped agent-wrapper
// (VisorServer+WrapperUpdate): by itself when its wrapper says an older
// version, once the session is idle and never mid-turn; at another
// session's ask (restart_agent), with its refusals; and list_sessions
// saying each session's wrapper. Wrappers are only recorded as started,
// and their hellos played (takeDriven): nothing runs an agent.

import Foundation
import Synchronization
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

/// Starts nothing: each wrapper's start written down, every one running
/// until the test ends.
private final class RecordingHosting: AgentHosting {
    let program: String
    let starts = Mutex<[WrapperStart]>([])
    let over = Mutex(false)

    init(program: String) { self.program = program }

    @MainActor func startWrapper(_ start: WrapperStart) throws -> Int32 {
        starts.withLock { $0.append(start) }
        return 2_147_480_321
    }

    func wrapperEnded(_ pid: Int32) -> Int32? { over.withLock { $0 } ? 0 : nil }
}

/// A dial-in session's process as the server holds it (VisorDriver's
/// DrivenProcess in the app): whether its wrapper has said its state is
/// the test's to say.
@MainActor
private final class WrapperStream: HandingBackProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = true
    var model: String?
    var effort: String?
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var takesHandBack: Bool { true }
    var takesModelLive: Bool { true }
    var stateTold = true
    var idleSaidAt: ContinuousClock.Instant?
    var turnSaidAt: ContinuousClock.Instant?
    var backgroundSaid: [StatusItem]?
    var sent: [String] = []

    init() { (events, _) = AsyncStream.makeStream() }

    func send(_ text: String) throws { sent.append(text) }
    func start() throws {}
    func interrupt() {}
    func stop() {}
    func end(within deadline: Duration) async {}
    func handBack() {}
    func changeModel(_ model: String?, effort: String?) {}
    func setMemoryLimit(_ bytes: UInt64) {}
}

extension ServerTests {
@Suite @MainActor final class WrapperUpdateTests {
    private var server: VisorServer!
    private var root: URL!
    private var hosting: RecordingHosting!
    private var folder: URL!
    /// The PATH before a test put a program first on it.
    private var savedPath: String?

    init() throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-wrapper-update-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        // agent-wrapper beside the "host" program, as in the app's Helpers.
        let helpers = root.appendingPathComponent("Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        _ = FileManager.default.createFile(atPath: helpers.appendingPathComponent("agent-wrapper").path, contents: Data("#!/bin/sh\n".utf8),
                                           attributes: [.posixPermissions: 0o755])
        folder = root.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        hosting = RecordingHosting(program: helpers.appendingPathComponent("visor-agent-host").path)
        ServerPlatform.current.agentHosts = hosting
        server = VisorServer(port: ServerTestCase.freePort())
        server.drivenProcess = { _ in WrapperStream() }
        server.nativeWrappers.driverURL = "unix:///tmp/visor-wrapper-update-test.sock"
        server.nativeWrappers.releaseGrace = .seconds(600)
        server.nativeWrappers.readVersion = { _ in "0.20.0" }
    }

    isolated deinit {
        if let savedPath { setenv("PATH", savedPath, 1) }
        server.stop()
        hosting.over.withLock { $0 = true }
        ServerPlatform.current.agentHosts = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    /// A native session on `conversation` (its own unless said), its agent started under
    /// agent-wrapper (its start recorded); not yet said hello.
    private func dialIn(_ id: String, title: String? = nil, conversation: String? = nil) throws -> SessionRecord {
        let info = SessionInfo(id: id, agent: .claude, cwd: folder.path, title: title ?? id, created: 0)
        let record = SessionRecord(info: info, process: IdleProcess(agent: .claude, cwd: folder.path, skipPermissions: true, resume: conversation ?? "conv-\(id)"),
                                   entries: [])
        server.sessions.append(record)
        #expect(server.startsNativeAgent(record), "started under agent-wrapper")
        #expect(server.isDialIn(record))
        return record
    }

    /// `record`'s wrapper says hello, at `version`.
    private func hello(_ record: SessionRecord, version: String?) {
        var info = SessionInfo(id: record.info.id, agent: .claude, cwd: folder.path, title: record.info.title, created: 0)
        info.wrapperVersion = version
        server.takeDriven(info, process: record.process)
    }

    /// A native session whose agent runs under `version`'s wrapper, idle,
    /// set so without a hello (which would move it by itself).
    private func running(_ id: String, title: String? = nil, version: String?) throws -> SessionRecord {
        let record = try dialIn(id, title: title)
        record.info.wrapperVersion = version
        server.setAgentState(record, .running)
        return record
    }

    private var starts: [WrapperStart] { hosting.starts.withLock { $0 } }

    /// Its wrapper says a turn is running, as DrivenProcess hears it.
    private func turnBegins(_ record: SessionRecord) {
        (record.process as? WrapperStream)?.turnSaidAt = .now
        server.handle(.busy(true), from: record)
    }

    /// Its wrapper says its turn is idle, as DrivenProcess hears it.
    private func turnEnds(_ record: SessionRecord) {
        (record.process as? WrapperStream)?.idleSaidAt = .now
        server.handle(.busy(false), from: record)
    }

    private func startCount(_ id: String) -> Int {
        starts.filter { $0.environment["VISOR_SESSION"] == id }.count
    }

    private func until(_ seconds: Double = 5, _ done: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// Time for anything a hello set going to have happened.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(400))
    }

    private func ask(_ target: String, from caller: SessionRecord) async -> Envelope {
        var envelope = Envelope(type: "agent")
        envelope.mode = "restartAgent"
        envelope.id = "r1"
        envelope.session = target
        return await server.restartAgentAsked(envelope, caller: caller)
    }

    // MARK: - Versions

    @Test func versionsCompareByNumber() {
        #expect(NativeWrappers.isOlder("0.9.0", than: "0.10.0"))
        #expect(!NativeWrappers.isOlder("0.10.0", than: "0.9.0"))
        #expect(NativeWrappers.isOlder("0.19.0", than: "0.20.0"))
        #expect(!NativeWrappers.isOlder("0.20.0", than: "0.20.0"))
        #expect(!NativeWrappers.isOlder("0.21.0", than: "0.20.0"))
        #expect(NativeWrappers.isOlder("0.20.0", than: "1.0.0"))
        #expect(NativeWrappers.isOlder("0.20", than: "0.20.1"), "a missing part is 0")
        #expect(NativeWrappers.isOlder(nil, than: "0.0.1"), "none said is older than anything")
        #expect(NativeWrappers.isOlder("", than: "0.20.0"))
        #expect(NativeWrappers.isOlder("unknown", than: "0.20.0"))
        #expect(!NativeWrappers.isOlder(nil, than: ""), "nothing is older than no version")
        #expect(NativeWrappers.parseVersion("agent-wrapper 0.20.0\n") == "0.20.0")
        #expect(NativeWrappers.parseVersion("usage: agent-wrapper") == nil)
        #expect(NativeWrappers.parseVersion("") == nil)
    }

    // MARK: - Moved by itself

    @Test func anIdleSessionUnderAnOlderWrapperMovesOntoTheShippedOne() async throws {
        let record = try dialIn("idle")
        #expect(startCount("idle") == 1)
        hello(record, version: "0.19.0")
        await until { self.startCount("idle") == 2 }
        #expect(startCount("idle") == 2, "restarted onto the shipped wrapper")
        let job = try #require(starts.last?.environment["AGENT_JOB"])
        #expect(job.contains(#""resumeSessionID":"conv-idle""#), "on the same conversation")
        #expect(starts.last?.directory == folder.path, "in the same folder")
        #expect(record.notice?.contains("Its agent moved to agent-wrapper 0.20.0 (was 0.19.0).") == true)
        #expect(record.info.agentState == .starting, "until its new wrapper dials in")

        // The new wrapper dials in at the shipped version: nothing more.
        hello(record, version: "0.20.0")
        await settle()
        #expect(startCount("idle") == 2)
        #expect(record.info.agentState == .running)
        #expect(record.info.wrapperVersion == "0.20.0")
    }

    @Test func aBusySessionMovesOnlyOnceItsTurnHasEnded() async throws {
        let record = try dialIn("busy")
        hello(record, version: "0.19.0")
        turnBegins(record)
        await settle()
        #expect(startCount("busy") == 1, "never mid-turn")
        turnEnds(record)
        #expect(startCount("busy") == 2, "right after its turn")
    }

    @Test func aSessionWithMessagesQueuedWaitsForThemToGoOver() async throws {
        let record = try dialIn("queued")
        hello(record, version: "0.19.0")
        turnBegins(record)
        server.deliver("And then this", to: record)
        #expect(record.info.queued == ["And then this"])
        await settle()
        turnEnds(record)
        #expect((record.process as? WrapperStream)?.sent.contains("And then this") == true, "what waited went over first")
        #expect(startCount("queued") == 1, "not while what was queued is its agent's")
        turnBegins(record)
        turnEnds(record)
        #expect(startCount("queued") == 2, "once that turn ended with nothing queued")
    }

    /// A message handed over after the wrapper last said it was idle (that
    /// report made before it had the message, and arriving after): the
    /// session counts as working until a turn has begun and ended.
    @Test func aMessageJustHandedOverHoldsTheMove() async throws {
        let record = try dialIn("sent")
        hello(record, version: "0.19.0")
        server.deliver("Look at this", to: record)
        #expect((record.process as? WrapperStream)?.sent == ["Look at this"])
        turnEnds(record)
        #expect(!record.info.busy, "the wrapper's stale idle report")
        await settle()
        #expect(startCount("sent") == 1, "not under a message just handed over")
        turnBegins(record)
        turnEnds(record)
        #expect(startCount("sent") == 2, "once that message's turn has ended")
    }

    private let build = StatusItem(id: "b1", kind: .shell, label: "Watching the build", running: true)

    /// What an agent has in the background ends with it, and it would never
    /// hear of it: the move waits, idle as the session looks.
    @Test func aSessionWithBackgroundWorkWaitsForItsEnd() async throws {
        server.backgroundHeardWithin = .milliseconds(600)
        let record = try dialIn("background")
        hello(record, version: "0.19.0")
        server.handle(.background([build]), from: record)
        await settle()
        #expect(startCount("background") == 1, "not under its background work")
        turnBegins(record)
        turnEnds(record)
        #expect(startCount("background") == 1, "nor at a turn's end")
        server.handle(.background([]), from: record)
        server.moveWrapperIfIdle(record)
        #expect(startCount("background") == 1, "its agent has yet to hear that it ended")
        await until { self.startCount("background") == 2 }
        #expect(startCount("background") == 2, "once it has ended")
        #expect(record.info.queued.isEmpty, "nothing was lost, so nothing is told")
    }

    /// Some agents always have something in the background: the move goes
    /// ahead in the end, between turns, and the next agent is told.
    @Test func aSessionAlwaysWithBackgroundWorkMovesInTheEndAndIsTold() async throws {
        server.wrapperMoveWaitsForBackground = .milliseconds(700)
        let record = try dialIn("always")
        hello(record, version: "0.19.0")
        server.handle(.background([build]), from: record)
        turnBegins(record)
        await settle()
        #expect(startCount("always") == 1)
        try await Task.sleep(for: .milliseconds(700))
        #expect(startCount("always") == 1, "never mid-turn")
        turnEnds(record)
        #expect(startCount("always") == 2)
        #expect(record.info.queued.first?.contains("- Watching the build") == true)
    }

    /// With no turn to end, it goes ahead by itself.
    @Test func anIdleSessionWithBackgroundWorkMovesInTheEnd() async throws {
        server.wrapperMoveWaitsForBackground = .milliseconds(700)
        let record = try dialIn("idling")
        hello(record, version: "0.19.0")
        server.handle(.background([build]), from: record)
        await settle()
        #expect(startCount("idling") == 1)
        await until { self.startCount("idling") == 2 }
        #expect(startCount("idling") == 2)
        #expect(record.info.queued.count == 1)
    }

    /// The turn that tells the agent of its background work's end is let
    /// finish.
    @Test func theTurnAfterItsBackgroundWorkIsLetFinish() async throws {
        server.backgroundHeardWithin = .milliseconds(300)
        let record = try dialIn("heard")
        hello(record, version: "0.19.0")
        server.handle(.background([build]), from: record)
        server.handle(.background([]), from: record)
        turnBegins(record)
        try await Task.sleep(for: .milliseconds(700))
        #expect(startCount("heard") == 1, "never mid-turn")
        turnEnds(record)
        #expect(startCount("heard") == 2)
    }

    /// The wrapper has said what runs in the background, and the session has
    /// yet to be told.
    @Test func backgroundWorkOnlyItsWrapperKnowsOfCounts() async throws {
        let record = try dialIn("early")
        try #require(record.process as? WrapperStream).backgroundSaid = [build]
        hello(record, version: "0.19.0")
        await settle()
        #expect(startCount("early") == 1)
    }

    /// The person's Restart Agent ends it all the same: the next agent is told.
    @Test func aRestartThatEndsBackgroundWorkIsTold() async throws {
        let record = try running("told", version: "0.20.0")
        server.handle(.background([build]), from: record)
        server.restartAgent(record)
        #expect(startCount("told") == 2)
        #expect(record.info.queued.count == 1)
        #expect(record.info.queued.first?.contains("Your process was restarted from Visor, so what you had running in the background") == true)
        #expect(record.info.queued.first?.contains("- Watching the build") == true)
    }

    /// In the middle of a turn: told of that and of its background, at once.
    @Test func aRestartMidTurnIsToldOnce() async throws {
        let record = try running("cut", version: "0.20.0")
        server.handle(.background([build]), from: record)
        turnBegins(record)
        server.restartAgent(record)
        #expect(record.info.queued.count == 1)
        #expect(record.info.queued.first?.hasPrefix(VisorServer.restartNudge) == true)
        #expect(record.info.queued.first?.contains("- Watching the build") == true)
    }

    @Test func restartAgentRefusesUnderBackgroundWork() async throws {
        let caller = try running("caller", version: "0.20.0")
        let record = try running("asked", version: "0.19.0")
        server.handle(.background([build]), from: record)
        let reply = await ask("asked", from: caller)
        #expect(reply.error?.contains("has work in the background, which would end with its agent (Watching the build)") == true)
        #expect(startCount("asked") == 1)
    }

    /// A permission prompt waiting for the person: never dropped by a move.
    @Test func aSessionWaitingForApprovalWaits() async throws {
        let record = try dialIn("asking")
        hello(record, version: "0.19.0")
        record.setPendingApproval(ApprovalRequest(id: "p1", tool: "Bash", summary: "Run it"))
        await settle()
        #expect(startCount("asking") == 1, "its prompt isn't dropped")
        server.moveWrapperIfIdle(record)
        #expect(startCount("asking") == 1, "not while it waits for the person")
        // Answered: its turn goes on, then ends (an ended turn clears its
        // prompt).
        record.setPendingApproval(nil)
        turnBegins(record)
        turnEnds(record)
        #expect(startCount("asking") == 2, "once answered and its turn has ended")
    }

    @Test func itWaitsForItsWrapperToSayWhatItIsDoing() async throws {
        let record = try dialIn("untold")
        let stream = try #require(record.process as? WrapperStream)
        stream.stateTold = false
        hello(record, version: "0.19.0")
        await settle()
        #expect(startCount("untold") == 1, "its turn isn't known yet")
        stream.stateTold = true
        await until { self.startCount("untold") == 2 }
        #expect(startCount("untold") == 2, "idle, once said")
    }

    @Test func aStoppedSessionStaysStopped() async throws {
        let record = try dialIn("stopped")
        hello(record, version: "0.19.0")
        turnBegins(record)
        await settle()
        server.stopAgent(record)
        turnEnds(record)
        await settle()
        #expect(record.info.agentState == .stopped)
        #expect(startCount("stopped") == 1, "nothing started")
    }

    @Test func anArchivedSessionIsLeftAlone() async throws {
        let record = try dialIn("archived")
        hello(record, version: "0.19.0")
        turnBegins(record)
        await settle()
        server.archive(record)
        turnEnds(record)
        await settle()
        #expect(record.info.archived)
        #expect(startCount("archived") == 1, "nothing started")
    }

    @Test func aCurrentWrapperIsLeftAlone() async throws {
        let record = try dialIn("current")
        hello(record, version: "0.20.0")
        await settle()
        #expect(startCount("current") == 1)
        #expect(record.notice == nil)
    }

    @Test func aWrapperStillOldAfterItsMoveIsNotMovedAgain() async throws {
        let record = try dialIn("again")
        hello(record, version: "0.19.0")
        await until { self.startCount("again") == 2 }
        #expect(startCount("again") == 2)
        // The upgrade didn't take: the new wrapper says the old version.
        hello(record, version: "0.19.0")
        await settle()
        turnBegins(record)
        turnEnds(record)
        await settle()
        #expect(startCount("again") == 2, "once per shipped version")
    }

    @Test func withNoShippedVersionNothingMoves() async throws {
        server.nativeWrappers.readVersion = { _ in nil }
        let record = try dialIn("unknown")
        hello(record, version: "0.19.0")
        await settle()
        turnBegins(record)
        turnEnds(record)
        await settle()
        #expect(startCount("unknown") == 1)
    }

    @Test func aWrapperThatSaysNoVersionIsOlder() async throws {
        let record = try dialIn("silent")
        hello(record, version: nil)
        await until { self.startCount("silent") == 2 }
        #expect(startCount("silent") == 2)
        #expect(record.notice?.contains("Its agent moved to agent-wrapper 0.20.0 (was one that didn't say its version).") == true)
    }

    // MARK: - list_sessions

    @Test func listSessionsSaysEachSessionsWrapper() async throws {
        _ = await server.nativeWrappers.shippedVersion()
        let caller = try running("caller", version: "0.20.0")
        _ = try running("behind", version: "0.19.0")
        _ = try running("current", version: "0.20.0")
        _ = try running("none", version: nil)
        // In the Sessions container: its wrapper said too, behind or not.
        let contained = SessionRecord(info: SessionInfo(id: "contained", agent: .claude, cwd: "/tmp", title: "contained", created: 0),
                                      process: WrapperStream(), entries: [])
        contained.driven = true
        contained.move = AgentJobMove(agent: "c-1", session: "contained", title: "contained", resume: "c", cwd: "/tmp",
                                      runsOn: PlacedContainer.sessions.rawValue)
        contained.info.wrapperVersion = "0.19.0"
        server.sessions.append(contained)
        #expect(contained.info.placement == .container)
        var envelope = Envelope(type: "agent")
        envelope.mode = "sessions"
        let text = server.answer(envelope, from: caller.info.id, named: caller.displayName, on: nil).text ?? ""
        let lines = text.split(separator: "\n").map(String.init)
        let behind = try #require(lines.first { $0.hasPrefix("behind — ") })
        #expect(behind == "behind — behind (Claude Code, idle) in \(folder.path); agent-wrapper 0.19.0 (behind: 0.20.0 ships)")
        let current = try #require(lines.first { $0.hasPrefix("current — ") })
        #expect(current == "current — current (Claude Code, idle) in \(folder.path); agent-wrapper 0.20.0")
        let none = try #require(lines.first { $0.hasPrefix("none — ") })
        #expect(none == "none — none (Claude Code, idle) in \(folder.path)", "nothing for a session with no wrapper version")
        let inContainer = try #require(lines.first { $0.hasPrefix("contained — ") })
        #expect(inContainer.hasSuffix("in /tmp; agent-wrapper 0.19.0 (behind: 0.20.0 ships)"), "\(inContainer)")
        #expect(VisorServer.wrapperLine("0.19.0", shipped: nil) == "; agent-wrapper 0.19.0", "behind what isn't known: not said")
    }

    // MARK: - restart_agent

    @Test func restartAgentMovesAnotherSessionsAgentOntoTheShippedWrapper() async throws {
        let caller = try running("asker", title: "Asker", version: "0.20.0")
        let target = try running("target", version: "0.19.0")
        #expect(startCount("target") == 1)
        let reply = await ask("target", from: caller)
        #expect(reply.error == nil, "\(reply.error ?? "")")
        #expect(reply.text?.contains("agent-wrapper 0.20.0") == true)
        #expect(startCount("target") == 2)
        let job = try #require(starts.last?.environment["AGENT_JOB"])
        #expect(job.contains(#""resumeSessionID":"conv-target""#), "on the same conversation")
        #expect(target.notice?.contains("Its agent was moved to agent-wrapper 0.20.0 (was 0.19.0) by Asker.") == true)
        hello(target, version: "0.20.0")
        await settle()
        #expect(startCount("target") == 2)
        #expect(target.info.agentState == .running)
    }

    @Test func restartAgentRefusesWhatIsntReadyToMove() async throws {
        let caller = try running("asker", version: "0.20.0")
        func refused(_ target: String, _ words: String, _ comment: Comment) async {
            let before = starts.count
            let reply = await ask(target, from: caller)
            #expect(reply.error?.contains(words) == true, "\(comment): \(reply.error ?? reply.text ?? "")")
            #expect(starts.count == before, "\(comment): nothing started")
        }
        await refused("nowhere", "No such session here", "an unknown session")
        await refused("asker", "never this session's own", "the caller's own")

        _ = try running("current", version: "0.20.0")
        await refused("current", "already", "already on the shipped version")

        let busy = try running("busy", version: "0.19.0")
        turnBegins(busy)
        await refused("busy", "is working", "a busy session")

        let starting = try running("starting", version: "0.19.0")
        server.setAgentState(starting, .starting)
        await refused("starting", "is starting", "a starting session")

        let stopping = try running("stopping", version: "0.19.0")
        server.setAgentState(stopping, .stopping)
        await refused("stopping", "is stopping", "a stopping session")

        let stopped = try running("stopped", version: "0.19.0")
        server.setAgentState(stopped, .stopped)
        await refused("stopped", "is stopped", "a stopped session")

        let queued = try running("queued", version: "0.19.0")
        queued.enqueue("Later")
        await refused("queued", "messages waiting", "a session with messages queued")

        let archived = try running("archived", version: "0.19.0")
        server.archive(archived)
        await refused("archived", "is archived", "an archived session")

        // On a runner: not this computer's.
        let runner = SessionRecord(info: SessionInfo(id: "runner", agent: .claude, cwd: "/tmp", title: "Runner", created: 0),
                                   process: WrapperStream(), entries: [])
        runner.driven = true
        runner.move = AgentJobMove(agent: "r-1", session: "runner", title: "Runner", resume: "c", cwd: "/tmp", runsOn: "linux")
        runner.info.wrapperVersion = "0.19.0"
        runner.info.agentState = .running
        server.sessions.append(runner)
        #expect(runner.info.placement == .runner)
        await refused("runner", "doesn't run on this computer itself", "a runner's session")

        // On this computer, but not under agent-wrapper yet.
        let plain = SessionRecord(info: SessionInfo(id: "plain", agent: .claude, cwd: "/tmp", title: "Plain", created: 0),
                                  process: IdleProcess(agent: .claude, cwd: "/tmp", skipPermissions: true, resume: nil), entries: [])
        server.sessions.append(plain)
        await refused("plain", "doesn't run under agent-wrapper", "a session with no wrapper")
    }

    @Test func restartAgentRefusesUnderAMessageJustHandedOver() async throws {
        let caller = try running("asker", version: "0.20.0")
        let target = try running("target", version: "0.19.0")
        turnEnds(target)
        server.deliver("Look at this", to: target)
        turnEnds(target)
        #expect(!target.info.busy)
        let soon = await ask("target", from: caller)
        #expect(soon.error?.contains("it was just sent a message: try again when its turn ends") == true, "\(soon.error ?? "")")
        #expect(startCount("target") == 1)
        turnBegins(target)
        turnEnds(target)
        let after = await ask("target", from: caller)
        #expect(after.error == nil, "\(after.error ?? "")")
        #expect(startCount("target") == 2)
    }

    @Test func restartAgentRefusesASessionWaitingForApproval() async throws {
        let caller = try running("asker", version: "0.20.0")
        let target = try running("target", title: "Target", version: "0.19.0")
        turnBegins(target)
        target.setPendingApproval(ApprovalRequest(id: "p1", tool: "Bash", summary: "Run it"))
        let waiting = await ask("target", from: caller)
        #expect(waiting.error?.contains("“Target” is waiting for the person's approval: try again once it's answered") == true,
                "\(waiting.error ?? "")")
        #expect(startCount("target") == 1, "nothing changed")
        #expect(target.info.pendingApproval != nil)
        // Answered, and its turn over.
        target.setPendingApproval(nil)
        turnEnds(target)
        let after = await ask("target", from: caller)
        #expect(after.error == nil, "\(after.error ?? "")")
        #expect(startCount("target") == 2)
    }

    // MARK: - restart_agent for a replaced program

    /// Claude Code as npm installs it, at `version`, first on the PATH: its
    /// bin's link to the package's cli.js, beside its package.json.
    private func installClaude(_ version: String, in name: String = "npm") throws {
        let prefix = root.appendingPathComponent(name, isDirectory: true)
        let package = prefix.appendingPathComponent("lib/node_modules/@anthropic-ai/claude-code", isDirectory: true)
        let bin = prefix.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data(#"{"name":"@anthropic-ai/claude-code","version":"\#(version)"}"#.utf8).write(to: package.appendingPathComponent("package.json"))
        let cli = package.appendingPathComponent("cli.js")
        try? FileManager.default.removeItem(at: cli)
        _ = FileManager.default.createFile(atPath: cli.path, contents: Data("#!/bin/sh\n# \(version)\n".utf8), attributes: [.posixPermissions: 0o755])
        let link = bin.appendingPathComponent("claude")
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil {
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../lib/node_modules/@anthropic-ai/claude-code/cli.js")
        }
        onPath(bin)
    }

    /// `folder` first on the PATH until the test ends.
    private func onPath(_ folder: URL) {
        if savedPath == nil { savedPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin" }
        setenv("PATH", "\(folder.path):\(savedPath ?? "/usr/bin:/bin")", 1)
    }

    @Test func agentBinariesAreReadAndCompared() throws {
        try installClaude("2.1.325")
        let found = try #require(ToolPath.resolve("claude").flatMap(AgentBinary.read))
        #expect(found.version == "2.1.325", "its package's version")
        #expect(found.path?.hasSuffix("claude-code/cli.js") == true, "through its link")
        #expect(AgentBinary.version(printed: "2.1.356 (Claude Code)\n") == "2.1.356")
        #expect(AgentBinary.version(printed: "codex-cli 0.98.0") == "0.98.0")
        #expect(AgentBinary.version(printed: "command not found") == nil)
        #expect(AgentBinary(version: "2.1.325").replaced(by: AgentBinary(version: "2.1.356")))
        #expect(!AgentBinary(version: "2.1.325").replaced(by: AgentBinary(version: "2.1.325")))
        #expect(AgentBinary(path: "/a", size: 1).replaced(by: AgentBinary(path: "/a", size: 2)))
        #expect(!AgentBinary(path: "/a", size: 1).replaced(by: AgentBinary(path: "/a", size: 1)))
        #expect(!AgentBinary().replaced(by: AgentBinary(path: "/a")), "nothing known of the one it started with")
    }

    @Test func restartAgentRestartsAnAgentWhoseProgramWasUpgraded() async throws {
        try installClaude("2.1.325")
        let caller = try running("asker", title: "Asker", version: "0.20.0")
        let target = try running("target", version: "0.20.0")
        #expect(target.move?.agentBinary?.version == "2.1.325", "what its agent started with")
        let same = await ask("target", from: caller)
        #expect(same.error?.contains("already runs the shipped wrapper and the installed claude") == true, "\(same.error ?? "")")
        #expect(startCount("target") == 1)

        try installClaude("2.1.356")
        let reply = await ask("target", from: caller)
        #expect(reply.error == nil, "\(reply.error ?? "")")
        #expect(reply.text?.contains("Claude Code 2.1.356") == true)
        #expect(startCount("target") == 2)
        let job = try #require(starts.last?.environment["AGENT_JOB"])
        #expect(job.contains(#""resumeSessionID":"conv-target""#), "on the same conversation")
        #expect(target.notice?.contains("Its agent was restarted onto Claude Code 2.1.356 (was 2.1.325) by Asker.") == true)
        #expect(target.move?.agentBinary?.version == "2.1.356", "what its new agent started with")
    }

    @Test func restartAgentRestartsAnAgentWhoseProgramFileWasReplaced() async throws {
        // A program with no version to read: only its file tells.
        let bin = root.appendingPathComponent("plain-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = bin.appendingPathComponent("claude")
        _ = FileManager.default.createFile(atPath: claude.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        onPath(bin)
        let caller = try running("asker", title: "Asker", version: "0.20.0")
        let target = try running("target", version: "0.20.0")
        #expect(target.move?.agentBinary?.path != nil && target.move?.agentBinary?.version == nil)
        #expect((await ask("target", from: caller)).error?.contains("already runs") == true)

        try FileManager.default.removeItem(at: claude)
        _ = FileManager.default.createFile(atPath: claude.path, contents: Data("#!/bin/sh\n# a newer build\n".utf8),
                                           attributes: [.posixPermissions: 0o755])
        let reply = await ask("target", from: caller)
        #expect(reply.error == nil, "\(reply.error ?? "")")
        #expect(startCount("target") == 2)
        #expect(target.notice?.contains("Its agent was restarted onto the installed Claude Code (replaced since its agent started) by Asker.") == true)
    }

    @Test func aReplacedProgramStillWaitsForTheTurnAndTheApproval() async throws {
        try installClaude("2.1.325")
        let caller = try running("asker", version: "0.20.0")
        let target = try running("target", title: "Target", version: "0.20.0")
        try installClaude("2.1.356")
        turnBegins(target)
        let busy = await ask("target", from: caller)
        #expect(busy.error?.contains("is working") == true, "\(busy.error ?? "")")
        target.setPendingApproval(ApprovalRequest(id: "p1", tool: "Bash", summary: "Run it"))
        let asking = await ask("target", from: caller)
        #expect(asking.error?.contains("waiting for the person's approval") == true, "\(asking.error ?? "")")
        target.setPendingApproval(nil)
        turnEnds(target)
        server.deliver("Look at this", to: target)
        turnEnds(target)
        let sent = await ask("target", from: caller)
        #expect(sent.error?.contains("it was just sent a message") == true, "\(sent.error ?? "")")
        #expect(startCount("target") == 1, "nothing restarted")
        // And a replaced program never restarts an agent by itself.
        turnBegins(target)
        turnEnds(target)
        await settle()
        #expect(startCount("target") == 1)
    }

    @Test func restartAgentRefusesWithNoShippedVersion() async throws {
        server.nativeWrappers.readVersion = { _ in nil }
        let caller = try running("asker", version: "0.20.0")
        _ = try running("target", version: "0.19.0")
        let reply = await ask("target", from: caller)
        #expect(reply.error?.contains("isn't known here") == true, "\(reply.error ?? "")")
        #expect(startCount("target") == 1)
    }

    @Test func restartAgentWaitsTenMinutesAfterAnyMove() async throws {
        let caller = try running("asker", version: "0.20.0")
        // Moved by itself: its new wrapper still says the old version.
        let auto = try dialIn("auto")
        hello(auto, version: "0.19.0")
        await until { self.startCount("auto") == 2 }
        hello(auto, version: "0.19.0")
        await settle()
        #expect(startCount("auto") == 2)
        let soon = await ask("auto", from: caller)
        #expect(soon.error?.contains("less than 10 minutes ago") == true, "shared with the server's own move: \(soon.error ?? "")")
        #expect(startCount("auto") == 2)

        // Moved by restart_agent: not again so soon.
        let target = try running("target", version: "0.19.0")
        #expect((await ask("target", from: caller)).error == nil)
        #expect(startCount("target") == 2)
        target.info.wrapperVersion = "0.19.0"
        server.setAgentState(target, .running)
        let again = await ask("target", from: caller)
        #expect(again.error?.contains("less than 10 minutes ago") == true, "\(again.error ?? "")")
        #expect(startCount("target") == 2)

        // Ten minutes on: moved again.
        server.wrapperMoves["target"]?.at = Date().addingTimeInterval(-601)
        let later = await ask("target", from: caller)
        #expect(later.error == nil, "\(later.error ?? "")")
        #expect(startCount("target") == 3)
    }
}
}

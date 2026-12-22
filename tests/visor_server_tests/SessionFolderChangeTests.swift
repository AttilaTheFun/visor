// A session given another working directory from its inspector (`POST
// /api/sessions/<id>/folder`, VisorServer+SessionFolder): refused, with
// nothing changed, for a session in the Sessions container or on a runner,
// mid-turn, while its agent starts or stops, archived, during an update's
// watch and for a folder it can't be given; otherwise its agent ended, its
// conversation moved to the new folder's project, its record given the
// folder (kept in the sessions' store) and its agent made again there on
// the same conversation. A move that fails before its transcript moves
// leaves it where it was, its agent back there; once the transcript has
// moved, what can't be copied is answered as warnings, the move made. A native session under the real
// agent-wrapper, moved and then through a restart of the server, is the
// end-to-end test's (FolderMoveEndToEndTests).

import ClaudeTranscript
import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

/// The agents a harness made: where, and on which conversation.
@MainActor
private final class MadeAgents {
    var made: [(agent: FolderAgent, cwd: String, resume: String?)] = []
}

@MainActor
private final class FolderAgent: AgentProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = true
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    let resumeID: String?
    var resumeCommand: String? { nil }
    var processID: Int32? { started ? 4242 : nil }
    var started = false
    var ended = false

    init(resume: String?) {
        resumeID = resume
        (events, _) = AsyncStream.makeStream()
    }

    func send(_ text: String) throws { started = true }
    func start() throws { started = true }
    func interrupt() {}
    func stop() { ended = true }
    func end(within deadline: Duration) async { ended = true }
}

private final class FolderHarness: AgentHarness {
    let kind = AgentKind.claude
    let tool = "claude"
    let agents: MadeAgents

    init(_ agents: MadeAgents) { self.agents = agents }

    func catalog() -> AgentCatalog { AgentCatalog(agent: kind, models: []) }
    func transcript(id: String, cwd: String, limit: Int) -> [TranscriptEntry] { [] }
    func adoptHistory(id: String, cwd: String) {}

    @MainActor func makeProcess(cwd: String, skipPermissions: Bool, resume: String?) -> AgentProcess {
        let agent = FolderAgent(resume: resume)
        agents.made.append((agent, cwd, resume))
        return agent
    }
}

extension ServerTests {
@Suite(.serialized) @MainActor final class SessionFolderChangeTests {
    private var server: VisorServer!
    private let agents = MadeAgents()
    private let root: URL
    private let savedHome = ClaudeSessionFiles.home
    private var home: URL { root.appendingPathComponent("home", isDirectory: true) }
    private var old: String { root.appendingPathComponent("work/old").path }
    private var new: String { root.appendingPathComponent("work/new").path }

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-session-folder-" + UUID().uuidString, isDirectory: true)
        for folder in [root.appendingPathComponent("data").path, home.path, old, new] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        VisorServer.storeRoot = root.appendingPathComponent("data", isDirectory: true)
        VisorServer.secrets = MemorySecrets()
        ClaudeSessionFiles.home = home
        server = VisorServer(port: ServerTestCase.freePort())
        server.password = "pw"
        server.harnesses = AgentHarnesses([FolderHarness(agents)])
    }

    isolated deinit {
        server.stop()
        ClaudeSessionFiles.home = savedHome
        try? FileManager.default.removeItem(at: root)
    }

    /// A Claude Code session in the old folder on the conversation
    /// `conv-1`, its transcript in the old folder's project.
    private func session() throws -> SessionRecord {
        let info = SessionInfo(id: "S", agent: .claude, cwd: old, title: "Weather", resumeCommand: "cd \(old) && claude --resume conv-1", created: 0)
        let record = SessionRecord(info: info, process: server.makeProcess(info, resume: "conv-1"))
        server.sessions = [record]
        try write("{\"type\":\"user\"}\n", project(old) + "conv-1.jsonl")
        return record
    }

    private func project(_ folder: String) -> String { ".claude/projects/" + FolderMove.claudeProjectKey(folder) + "/" }

    private func write(_ text: String, _ path: String) throws {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: home.appendingPathComponent(path).path) }

    private func post(_ id: String, path: String) async -> HTTPResponse {
        let body = JSONValue.object(["path": .string(path)]).encoded()
        let request = HTTPRequest(method: "POST", path: "/api/sessions/\(id)/folder", headers: ["authorization": "Bearer pw"], body: body, trusted: false)
        return await withCheckedContinuation { done in server.route(request) { done.resume(returning: $0) } }
    }

    /// The session as the sessions' store keeps it.
    private func stored(_ id: String) throws -> StoredSession? {
        let rows = try SessionStore(path: VisorServer.storeURL.path).rows()
        guard let row = rows.first(where: { $0.id == id }) else { return nil }
        return try JSONDecoder().decode(StoredSession.self, from: Data(row.stored.utf8))
    }

    /// Nothing changed: its folder, its agent (none made since), its
    /// conversation where it was.
    private func expectUnmoved(_ record: SessionRecord, agentsBefore: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(record.info.cwd == old, sourceLocation: sourceLocation)
        #expect(agents.made.count == agentsBefore, "no agent made: \(agents.made.map(\.cwd))", sourceLocation: sourceLocation)
        #expect(exists(project(old) + "conv-1.jsonl"), sourceLocation: sourceLocation)
        #expect(!exists(project(new) + "conv-1.jsonl"), sourceLocation: sourceLocation)
    }

    @Test func midTurnItIsRefusedUntilTheTurnEnds() async throws {
        let record = try session()
        let before = agents.made.count
        record.info.busy = true
        let answer = await post("S", path: new)
        #expect(answer.status == 409)
        #expect(answer.body.contains("wait for it to finish"), "\(answer.body)")
        expectUnmoved(record, agentsBefore: before)
        #expect(!(agents.made.last?.agent.ended ?? true), "its agent left working")
    }

    @Test func aContainerSessionsFolderNeverChanges() async throws {
        let record = try session()
        let before = agents.made.count
        record.move = AgentJobMove(session: "S", title: "Weather", resume: "conv-1", cwd: old, runsOn: PlacedContainer.sessions.rawValue)
        record.driven = true
        #expect(record.info.placement == .container)
        let answer = await post("S", path: new)
        #expect(answer.status == 409)
        #expect(answer.body.contains("runs from its own folder in the Sessions directory"), "\(answer.body)")
        expectUnmoved(record, agentsBefore: before)
    }

    @Test func aRunnersSessionIsRefused() async throws {
        let record = try session()
        let before = agents.made.count
        record.move = AgentJobMove(session: "S", title: "Weather", resume: "conv-1", cwd: old, runsOn: "native")
        record.driven = true
        #expect(record.info.placement == .runner)
        let answer = await post("S", path: new)
        #expect(answer.status == 409)
        #expect(answer.body.contains("runs on a runner"), "\(answer.body)")
        expectUnmoved(record, agentsBefore: before)
    }

    @Test func whileItsAgentStartsOrStopsItIsRefused() async throws {
        let record = try session()
        let before = agents.made.count
        for state in [AgentState.starting, .stopping] {
            record.info.agentState = state
            let answer = await post("S", path: new)
            #expect(answer.status == 409, "\(state)")
            #expect(answer.body.contains("starting or stopping"), "\(state): \(answer.body)")
        }
        expectUnmoved(record, agentsBefore: before)
    }

    @Test func anArchivedSessionIsRefused() async throws {
        let record = try session()
        server.archive(record)
        let before = agents.made.count
        let answer = await post("S", path: new)
        #expect(answer.status == 409)
        #expect(answer.body.contains("is archived"), "\(answer.body)")
        expectUnmoved(record, agentsBefore: before)
    }

    @Test func duringAnUpdatesWatchItIsRefused() async throws {
        let record = try session()
        let before = agents.made.count
        // This process stands for a live watcher, the lock saying when it
        // started.
        let started = try #require(ServerPlatform.current.processes.startTime(of: getpid()), "the system says when it started")
        try Data("\(getpid()) \(started)\n".utf8).write(to: RelaunchWatchLock.url)
        defer { try? FileManager.default.removeItem(at: RelaunchWatchLock.url) }
        let answer = await post("S", path: new)
        #expect(answer.status == 409)
        #expect(answer.body.contains("An update is still being watched"), "\(answer.body)")
        expectUnmoved(record, agentsBefore: before)
    }

    @Test func aFolderItCantBeGivenIsRefusedInWords() async throws {
        let record = try session()
        let before = agents.made.count
        let file = root.appendingPathComponent("work/notes.txt")
        try "notes".write(to: file, atomically: true, encoding: .utf8)
        let cases = [("work/new", "is not a full path"), (new + "-missing", "There is no"), (file.path, "is a file, not a folder"),
                     (old, "is in \(old) already")]
        for (path, words) in cases {
            let answer = await post("S", path: path)
            #expect(answer.status == 400, "\(path)")
            #expect(answer.body.contains(words), "\(path): \(answer.body)")
        }
        let blank = await post("S", path: " ")
        #expect(blank.status == 400, "no folder at all")
        let nobody = await post("nobody", path: new)
        #expect(nobody.status == 404)
        expectUnmoved(record, agentsBefore: before)
    }

    @Test func itMovesItsConversationKeepsItsRecordAndResumesThere() async throws {
        let record = try session()
        let first = try #require(agents.made.last)
        let answer = await post("S", path: new)
        #expect(answer.status == 200, "\(answer.body)")
        #expect(Envelope.decode(answer.body)?.sessions?.first?.cwd == new, "answered with the session there: \(answer.body)")
        #expect(first.agent.ended, "its agent ended first")
        // Its record: the folder and the resume command.
        #expect(record.info.cwd == new)
        #expect(record.info.resumeCommand == "cd \(new) && claude --resume conv-1")
        // Its conversation, in the new folder's project.
        #expect(exists(project(new) + "conv-1.jsonl"))
        #expect(!exists(project(old) + "conv-1.jsonl"))
        #expect(Envelope.decode(answer.body)?.warnings == nil, "no warnings: \(answer.body)")
        // Its agent made again there, on the same conversation, and started.
        let resumed = try #require(agents.made.last)
        #expect(resumed.cwd == new && resumed.resume == "conv-1", "\(agents.made.map { ($0.cwd, $0.resume) })")
        #expect(record.process === resumed.agent)
        #expect(resumed.agent.started)
        #expect(record.info.agentState == .running)
        #expect(!record.held, "what is said goes to it again")
        // Kept: the sessions' store has the new folder and command.
        let kept = try #require(try stored("S"))
        #expect(kept.info.cwd == new)
        #expect(kept.info.resumeCommand == "cd \(new) && claude --resume conv-1")
    }

    @Test func aMoveThatFailsResumesItWhereItWas() async throws {
        let record = try session()
        // The new project has a conversation of the same id already: the
        // move stops before anything is moved.
        try write("{\"type\":\"user\",\"other\":true}\n", project(new) + "conv-1.jsonl")
        let answer = await post("S", path: new)
        #expect(answer.status == 400)
        #expect(answer.body.contains("Its folder wasn't changed:"), "\(answer.body)")
        #expect(answer.body.contains("is there already"), "\(answer.body)")
        #expect(record.info.cwd == old)
        #expect(record.info.resumeCommand == "cd \(old) && claude --resume conv-1")
        #expect(exists(project(old) + "conv-1.jsonl"), "nothing deleted")
        let resumed = try #require(agents.made.last)
        #expect(resumed.cwd == old && resumed.resume == "conv-1", "resumed where it was: \(agents.made.map { ($0.cwd, $0.resume) })")
        #expect(record.process === resumed.agent)
        #expect(resumed.agent.started)
        #expect(record.info.agentState == .running)
        #expect(!record.held)
        #expect(try stored("S")?.info.cwd == old, "the store as it was")
    }

    /// Once its transcript has moved, a memory that can't be copied (its
    /// folder in the new project is a file) and a .claude.json that can't be
    /// read are warnings: the session is in the new folder, resumed there
    /// with its conversation, and nothing is lost.
    @Test func whatCantBeCopiedAfterTheTranscriptMovesIsAWarning() async throws {
        let record = try session()
        try write("- [Notes](notes.md)\n", project(old) + "memory/MEMORY.md")
        try write("notes", project(old) + "memory/notes.md")
        try write("in the way", project(new) + "memory")
        try write("{not json", ".claude.json")
        let answer = await post("S", path: new)
        #expect(answer.status == 200, "\(answer.body)")
        let reply = try #require(Envelope.decode(answer.body))
        #expect(reply.sessions?.first?.cwd == new, "\(answer.body)")
        let warnings = reply.warnings ?? []
        #expect(warnings.count == 2, "\(warnings)")
        #expect(warnings.contains { $0.contains("memory wasn't copied") }, "\(warnings)")
        #expect(warnings.contains { $0.contains(".claude.json") }, "\(warnings)")
        // Moved and resumed there, on its conversation.
        #expect(record.info.cwd == new)
        #expect(record.info.resumeCommand == "cd \(new) && claude --resume conv-1")
        #expect(exists(project(new) + "conv-1.jsonl"))
        #expect(!exists(project(old) + "conv-1.jsonl"))
        let resumed = try #require(agents.made.last)
        #expect(resumed.cwd == new && resumed.resume == "conv-1", "\(agents.made.map { ($0.cwd, $0.resume) })")
        #expect(resumed.agent.started)
        #expect(try stored("S")?.info.cwd == new)
        // Nothing lost.
        #expect(exists(project(old) + "memory/notes.md"), "the old memory kept")
        #expect((try? String(contentsOf: home.appendingPathComponent(".claude.json"), encoding: .utf8)) == "{not json")
    }

    @Test func aStoppedAgentStaysStoppedInItsNewFolder() async throws {
        let record = try session()
        server.stopAgent(record)
        for _ in 0..<200 where record.info.agentState != .stopped || record.held {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let said = await server.moveFolder(record, to: new).problem
        #expect(said == nil, "\(said ?? "")")
        #expect(record.info.cwd == new)
        let made = try #require(agents.made.last)
        #expect(made.cwd == new && !made.agent.started, "made there, not started")
        #expect(record.info.agentState == .stopped)
    }
}
}

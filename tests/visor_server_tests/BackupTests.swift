// Sessions backed up to a folder and restored from it, on one server: the
// backup holds each session's conversation (to its last whole line) and
// Claude's memory beside the session as a move offers it, and no project;
// a restore starts a session that is gone again under its own id on the
// same conversation, in its folder (made empty when gone), puts back a
// conversation file that is missing or shorter (the shorter set aside) and
// a memory that is gone, and leaves one that has gone on since.

import ClaudeTranscript
import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class BackupTests {
    private var server: VisorServer!
    private var root: URL!
    private var home: URL!
    private var savedHome: URL!
    private let conversation = "aaaaaaaa-2222-3333-4444-555555555555"

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-backup-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        savedHome = ClaudeSessionFiles.home
        let made = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        home = URL(fileURLWithPath: String(cString: try #require(realpath(made.path, nil))), isDirectory: true)
        ClaudeSessionFiles.home = home
        server = VisorServer(port: 7987)
    }

    isolated deinit {
        ClaudeSessionFiles.home = savedHome
        try? FileManager.default.removeItem(at: root)
    }

    private let lines = [#"{"type":"user","message":{"content":"Build it"}}"#, #"{"type":"assistant","message":{"content":"Built."}}"#]

    /// A session in a folder of its own, with Claude's file for its
    /// conversation (and half a line being written at its end).
    private func session(_ id: String) throws -> (record: SessionRecord, file: URL) {
        let cwd = home.appendingPathComponent("Developer/app", isDirectory: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let folder = ClaudeSessionFiles.projectsRoot(home: home)
            .appendingPathComponent(ClaudeSessionFiles.projectDirectoryName(for: cwd.path), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(conversation + ".jsonl")
        try Data((lines.joined(separator: "\n") + "\n" + #"{"type":"user","#).utf8).write(to: file)
        var info = SessionInfo(id: id, agent: .claude, cwd: cwd.path, title: "App", created: 0)
        info.model = "opus"
        let record = SessionRecord(info: info, process: IdleProcess(agent: .claude, cwd: cwd.path, skipPermissions: true, resume: conversation))
        server.sessions.append(record)
        return (record, file)
    }

    private var whole: String { lines.joined(separator: "\n") + "\n" }

    @Test func testASessionThatIsGoneIsRestoredUnderItsOwnID() async throws {
        let (_, file) = try session("s1")
        let made = await server.backUp(nil, to: nil)
        let backup = try #require(made.backup, Comment(rawValue: made.message ?? ""))
        #expect(backup.sessions.map(\.id) == ["s1"])
        #expect((backup.sessions.first?.kept) == true)
        #expect(backup.path.hasPrefix(VisorServer.backupsFolder.path))
        // The conversation to its last whole line, beside the session.
        let kept = URL(fileURLWithPath: backup.path).appendingPathComponent("s1")
        #expect((try String(contentsOf: kept.appendingPathComponent("conversation-0.jsonl"), encoding: .utf8)) == whole)
        #expect(FileManager.default.fileExists(atPath: kept.appendingPathComponent("offer.json").path))
        #expect((VisorServer.keptBackups().map(\.path)) == [backup.path])

        // The update loses the session and its conversation.
        server.sessions = []
        try FileManager.default.removeItem(at: file)
        let restored = await server.restore(from: URL(fileURLWithPath: backup.path), only: nil)
        #expect((restored.backup?.sessions.first?.outcome) == "Restored.", Comment(rawValue: restored.message ?? ""))
        let record = try #require(server.session("s1"))
        #expect(record.process.resumeID == conversation)
        #expect(record.info.model == "opus")
        #expect(record.notice?.hasPrefix("Restored from a backup") == true)
        #expect((try String(contentsOf: file, encoding: .utf8)) == whole)
    }

    @Test func testAConversationThatWentOnStaysAndAShorterOneIsSetAside() async throws {
        let (_, file) = try session("s2")
        let made = await server.backUp(["s2"], to: nil)
        let backup = try #require(made.backup)
        let folder = URL(fileURLWithPath: backup.path)

        // Gone on since: left as it is, and so is the session.
        try Data((whole + #"{"type":"user","message":{"content":"And test it"}}"# + "\n").utf8).write(to: file)
        let longer = try String(contentsOf: file, encoding: .utf8)
        let again = await server.restore(from: folder, only: nil)
        #expect((again.backup?.sessions.first?.outcome) == "Here already: left as it is.")
        #expect((try String(contentsOf: file, encoding: .utf8)) == longer)

        // Cut short: the kept one put back, the short one set aside.
        try Data(lines[0].utf8).write(to: file)
        let mended = await server.restore(from: folder, only: ["s2"])
        #expect(mended.backup?.sessions.first?.outcome.hasPrefix("Here already; put back") == true)
        #expect((try String(contentsOf: file, encoding: .utf8)) == whole)
        let aside = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        #expect(aside.contains { $0.hasPrefix(conversation + ".jsonl.before-restore-") })
    }

    @Test func testASessionWithNoConversationIsSaidNotBackedUp() async throws {
        server.sessions = [SessionRecord(info: SessionInfo(id: "new", agent: .claude, cwd: "/tmp", title: "New", created: 0),
                                         process: IdleProcess(agent: .claude, cwd: "/tmp", skipPermissions: true, resume: nil))]
        let made = await server.backUp(nil, to: nil)
        let backup = try #require(made.backup)
        #expect((backup.sessions.first?.kept) == false)
        #expect((backup.sessions.first?.outcome) == "Not backed up: it has no conversation yet.")
    }

    /// On the wire: a backup and the backups kept, and the sessions a
    /// request is about.
    @Test func testABackupOnTheWire() throws {
        var e = Envelope(type: "backup")
        e.backup = SessionBackup(path: "/b/1", created: 5, from: "Mac", sessions: [SessionBackupItem(id: "s", title: "App", outcome: "Restored.", kept: true)],
                                 size: 9)
        e.backups = [e.backup!]
        e.sessionIDs = ["s"]
        let back = try #require(Envelope.decode(e.encoded(), defaultType: "reply"))
        #expect(back.backup == e.backup)
        #expect(back.backups == e.backups)
        #expect(back.sessionIDs == ["s"])
    }

    @Test func testABackupGoesIntoAFolderOfItsOwn() async throws {
        _ = try session("s3")
        let taken = root.appendingPathComponent("taken", isDirectory: true)
        try FileManager.default.createDirectory(at: taken, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: taken.appendingPathComponent("other"))
        let refused = await server.backUp(nil, to: taken)
        #expect(refused.type == "error")
    }

    /// A backup carries the agent's files and no project, even one with
    /// no remote (as a request from before 0.61 could ask): restored with
    /// its project gone, the session's folder is made empty, and its
    /// memory comes back.
    @Test func testABackupCarriesTheAgentsFilesAndNoProject() async throws {
        let (_, file) = try session("s4")
        let project = home.appendingPathComponent("Developer/app")
        try Data("let a = 1\n".utf8).write(to: project.appendingPathComponent("main.swift"))
        _ = await ProjectSurvey.git(["init", "-q"], in: project.path)
        _ = await ProjectSurvey.git(["add", "."], in: project.path)
        _ = await ProjectSurvey.git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-q", "-m", "First"], in: project.path)
        let memory = file.deletingLastPathComponent().appendingPathComponent("memory", isDirectory: true)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        try Data("remember".utf8).write(to: memory.appendingPathComponent("MEMORY.md"))

        let old = try #require(Envelope.decode(#"{"type":"backup","sessionIDs":["s4"],"projects":true}"#, defaultType: "backup"))
        let made = await server.backUp(old.sessionIDs, to: nil)
        let backup = try #require(made.backup)
        #expect((backup.sessions.first?.outcome) == "Backed up.")
        let kept = URL(fileURLWithPath: backup.path).appendingPathComponent("s4")
        #expect((try FileManager.default.contentsOfDirectory(atPath: kept.path)).sorted() == ["conversation-0.jsonl", "memory.tgz", "offer.json"])

        server.sessions = []
        try FileManager.default.removeItem(at: project)
        try FileManager.default.removeItem(at: memory)
        let restored = await server.restore(from: URL(fileURLWithPath: backup.path), only: nil)
        #expect((restored.backup?.sessions.first?.outcome) == "Restored.", Comment(rawValue: restored.message ?? ""))
        #expect((try FileManager.default.contentsOfDirectory(atPath: project.path)).isEmpty, "made empty: no project in a backup")
        #expect((try String(contentsOf: memory.appendingPathComponent("MEMORY.md"), encoding: .utf8)) == "remember")
        #expect(server.session("s4")?.info.cwd == project.path)
    }
}
}

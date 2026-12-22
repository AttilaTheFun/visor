// One session given another working directory (FolderMove, the engine of a
// session's Working Directory…): its Claude Code transcript and folder
// moved by id; the project's memory and .claude.json entry copied, never
// taken from the old folder, a clashing memory kept under the folder's
// prefix and not brought twice; an old project left empty removed; once the
// transcript has moved, what can't be copied a warning, the move made all
// the same; a Codex rollout given the folder; the same folder by another
// name a move; the folders it refuses; and nothing changed by a plan.

import Foundation
import VisorProtocol
@testable import VisorServer
import Testing
import VisorSystem

extension ServerTests {
@Suite final class FolderMoveTests {
    private let root: URL
    private var home: URL { root.appendingPathComponent("home", isDirectory: true) }
    private var old: String { root.appendingPathComponent("work/old").path }
    private var new: String { root.appendingPathComponent("work/new").path }
    /// Visor's sessions, as the server holds them.
    private var sessions: [SessionInfo] = []

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folder-move-\(UUID().uuidString)", isDirectory: true)
        for folder in [home.path, old, new] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Fixtures

    private func session(_ id: String, _ agent: AgentKind, in folder: String, resume: String?) -> SessionInfo {
        let tool = agent == .codex ? "codex resume" : "\(agent.rawValue) --resume"
        return SessionInfo(id: id, agent: agent, cwd: folder, title: "Session \(id)",
                           resumeCommand: resume.map { "cd \(folder) && \(tool) \($0)" }, created: 1_700_000_000)
    }

    /// Each session's agent's id for its conversation.
    private var resumes: [String: String] = [:]

    private func add(_ id: String, _ agent: AgentKind, in folder: String, resume: String?) {
        sessions.append(session(id, agent, in: folder, resume: resume))
        resumes[id] = resume
    }

    private func write(_ text: String, _ path: String) throws {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String) -> String? { try? String(contentsOf: home.appendingPathComponent(path), encoding: .utf8) }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: home.appendingPathComponent(path).path) }

    /// Claude Code's project folder for a folder, under the home.
    private func project(_ folder: String) -> String { ".claude/projects/" + FolderMove.claudeProjectKey(folder) + "/" }

    /// Two Claude Code sessions in the old folder (the second only when
    /// `shared`), the first with a transcript folder; the project's memory
    /// and .claude.json's entry; a line of prompt history.
    private func claudeFixture(shared: Bool) throws {
        add("moving", .claude, in: old, resume: "aaaa")
        if shared { add("staying", .claude, in: old, resume: "bbbb") }
        try write("{\"type\":\"user\"}\n", project(old) + "aaaa.jsonl")
        try write("{}", project(old) + "aaaa/subagents/agent-1.jsonl")
        if shared { try write("{\"type\":\"user\"}\n", project(old) + "bbbb.jsonl") }
        try write("- [Notes](notes.md) — old\n- [Same](same.md)\n", project(old) + "memory/MEMORY.md")
        try write("old notes", project(old) + "memory/notes.md")
        try write("same everywhere", project(old) + "memory/same.md")
        try write("{\"userID\":\"u\",\"projects\":{\"\(old)\":{\"allowedTools\":[\"Bash\"]}}}", ".claude.json")
        try write("{\"display\":\"hi\",\"project\":\"\(old)\"}\n", ".claude/history.jsonl")
    }

    /// The session `id` planned for `folder` and its plan applied, its
    /// record then kept as the server keeps it.
    @discardableResult
    private func moveSession(_ id: String, to folder: String) throws -> (FolderMove.Plan, FolderMove.Outcome) {
        let index = try #require(sessions.firstIndex { $0.id == id })
        let move = FolderMove(target: folder, home: home)
        let plan = try move.plan(sessions[index], resumeID: resumes[id])
        let outcome = try move.apply(plan)
        sessions[index] = plan.session
        return (plan, outcome)
    }

    private func info(_ id: String) -> SessionInfo? { sessions.first { $0.id == id } }

    /// Every file and folder under the root, with what each file holds.
    private func snapshot() -> [String: Data] {
        var files: [String: Data] = [:]
        guard let paths = FileManager.default.enumerator(atPath: root.path) else { return files }
        for case let path as String in paths {
            // A folder: nothing to read, but there.
            files[path] = FileManager.default.contents(atPath: root.appendingPathComponent(path).path) ?? Data()
        }
        return files
    }

    // MARK: Tests

    @Test func whileAnotherSessionIsInTheOldFolderItsMemoryIsCopied() throws {
        try claudeFixture(shared: true)
        let history = read(".claude/history.jsonl")
        let (plan, outcome) = try moveSession("moving", to: new)
        #expect(plan.claudeFiles == ["aaaa.jsonl", "aaaa"])
        #expect(plan.memoryFiles == ["notes.md", "same.md"])

        // The conversation moved, by id; the other session's stays.
        #expect(read(project(new) + "aaaa.jsonl") != nil)
        #expect(read(project(new) + "aaaa/subagents/agent-1.jsonl") != nil)
        #expect(!exists(project(old) + "aaaa.jsonl"))
        #expect(!exists(project(old) + "aaaa"))
        #expect(read(project(old) + "bbbb.jsonl") != nil, "the other session's transcript stays")
        #expect(!exists(project(new) + "bbbb.jsonl"))

        // The memory in both.
        #expect(read(project(old) + "memory/notes.md") == "old notes", "the old memory stays")
        #expect(read(project(old) + "memory/MEMORY.md") == "- [Notes](notes.md) — old\n- [Same](same.md)\n")
        #expect(read(project(new) + "memory/notes.md") == "old notes")
        #expect(read(project(new) + "memory/MEMORY.md") == "- [Notes](notes.md) — old\n- [Same](same.md)\n")

        // .claude.json's entry in both; the history as it was.
        let config = try #require(read(".claude.json"))
        #expect(config.contains("\"\(old)\""), "\(config)")
        #expect(config.contains("\"\(FolderMove.claudeFolder(new))\""), "\(config)")
        #expect(read(".claude/history.jsonl") == history)

        // Visor's record: this session's alone.
        #expect(info("moving")?.cwd == new)
        #expect(info("moving")?.resumeCommand == "cd \(new) && claude --resume aaaa")
        #expect(info("staying")?.cwd == old)
        #expect(outcome.done.contains { $0.contains("memory copied") }, "\(outcome)")
        #expect(outcome.warnings.isEmpty, "\(outcome.warnings)")
    }

    /// .claude.json keeps its mode when its entry is copied (Claude Code
    /// keeps it its owner's alone): never put back at the default 0644.
    @Test func claudeJSONKeepsItsMode() throws {
        try claudeFixture(shared: false)
        let config = home.appendingPathComponent(".claude.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        _ = try moveSession("moving", to: new)
        #expect(try #require(read(".claude.json")).contains("\"\(FolderMove.claudeFolder(new))\""), "the entry copied")
        #expect(PrivateFile.mode(of: config) == 0o600)
    }

    /// With no other session of Visor's there, the old folder keeps its
    /// memory and entry all the same: Claude Code may be run there outside
    /// Visor.
    @Test func withNoOtherSessionThereItsMemoryIsStillCopied() throws {
        try claudeFixture(shared: false)
        let (_, outcome) = try moveSession("moving", to: new)
        #expect(read(project(new) + "aaaa.jsonl") != nil)
        #expect(!exists(project(old) + "aaaa.jsonl"))
        #expect(read(project(new) + "memory/notes.md") == "old notes")
        #expect(read(project(new) + "memory/MEMORY.md") == "- [Notes](notes.md) — old\n- [Same](same.md)\n")
        #expect(read(project(old) + "memory/notes.md") == "old notes", "the old project keeps its memory")
        #expect(read(project(old) + "memory/MEMORY.md") == "- [Notes](notes.md) — old\n- [Same](same.md)\n")
        let config = try #require(read(".claude.json"))
        #expect(config.contains("\"\(old)\""), "the old entry kept: \(config)")
        #expect(config.contains("\"\(FolderMove.claudeFolder(new))\""), "\(config)")
        #expect(config.contains("userID"), "the rest kept")
        #expect(outcome.done.contains { $0.contains("memory copied") }, "\(outcome)")
        #expect(outcome.done.contains { $0.contains("projects[\"\(old)\"] copied to projects[\"\(FolderMove.claudeFolder(new))\"]") },
                "the keys written said: \(outcome)")
    }

    @Test func anOldProjectLeftEmptyGoes() throws {
        add("alone", .claude, in: old, resume: "aaaa")
        try write("{\"type\":\"user\"}\n", project(old) + "aaaa.jsonl")
        let (_, outcome) = try moveSession("alone", to: new)
        #expect(read(project(new) + "aaaa.jsonl") != nil)
        #expect(!exists(project(old)), "nothing left in it: removed")
        #expect(outcome.warnings.isEmpty, "\(outcome.warnings)")
    }

    /// Once the transcript has moved, a memory that can't be copied (its
    /// folder in the new project is a file) and a .claude.json that can't be
    /// read are warnings: the move is made, and nothing is lost.
    @Test func afterTheTranscriptMovesProblemsAreWarnings() throws {
        try claudeFixture(shared: false)
        try write("in the way", project(new) + "memory")
        try write("{not json", ".claude.json")
        let (plan, outcome) = try moveSession("moving", to: new)
        #expect(plan.session.cwd == new)
        #expect(read(project(new) + "aaaa.jsonl") != nil, "the conversation in the new project")
        #expect(read(project(new) + "aaaa/subagents/agent-1.jsonl") != nil)
        #expect(!exists(project(old) + "aaaa.jsonl"))
        #expect(outcome.warnings.count == 2, "\(outcome.warnings)")
        #expect(outcome.warnings.contains { $0.contains("memory wasn't copied") }, "\(outcome.warnings)")
        #expect(outcome.warnings.contains { $0.contains(".claude.json") && $0.contains("wasn't copied") }, "\(outcome.warnings)")
        // Nothing lost: the old memory and the file as they were.
        #expect(read(project(old) + "memory/notes.md") == "old notes")
        #expect(read(project(old) + "memory/MEMORY.md") == "- [Notes](notes.md) — old\n- [Same](same.md)\n")
        #expect(read(project(new) + "memory") == "in the way")
        #expect(read(".claude.json") == "{not json")
        #expect(info("moving")?.cwd == new)
    }

    @Test func aClashingMemoryIsKeptUnderTheFoldersPrefixAndNotBroughtTwice() throws {
        try claudeFixture(shared: true)
        try write("- [Notes](notes.md) — new\n", project(new) + "memory/MEMORY.md")
        try write("new notes", project(new) + "memory/notes.md")
        try write("same everywhere", project(new) + "memory/same.md")
        let (plan, _) = try moveSession("moving", to: new)
        #expect(plan.memoryRenames == [FolderMove.claudeProjectKey(old) + "/memory/notes.md": "old-notes.md"])
        #expect(read(project(new) + "memory/notes.md") == "new notes", "never overwritten")
        #expect(read(project(new) + "memory/old-notes.md") == "old notes")
        #expect(read(project(new) + "memory/same.md") == "same everywhere")
        #expect(!exists(project(new) + "memory/old-same.md"), "an identical file is dropped")
        let index = try #require(read(project(new) + "memory/MEMORY.md"))
        #expect(index.hasPrefix("- [Notes](notes.md) — new\n"), "\(index)")
        #expect(index.contains("## From \(old)\n\n- [Notes](old-notes.md) — old\n- [Same](same.md)\n"), "\(index)")

        // The other session follows, the last in the old folder: what was
        // copied already isn't brought again.
        try moveSession("staying", to: new)
        let names = try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(project(new) + "memory").path).sorted()
        #expect(names == ["MEMORY.md", "notes.md", "old-notes.md", "same.md"])
        let again = try #require(read(project(new) + "memory/MEMORY.md"))
        #expect(again.components(separatedBy: "## From").count == 2, "\(again)")
        #expect(!exists(project(old) + "aaaa.jsonl") && !exists(project(old) + "bbbb.jsonl"), "both conversations moved")
        #expect(read(project(old) + "memory/notes.md") == "old notes", "the old project keeps its memory")
    }

    @Test func aCodexThreadsRolloutIsGivenTheFolder() throws {
        add("codex", .codex, in: old, resume: "cccc-3")
        let rollout = ".codex/sessions/2026/11/24/rollout-2026-11-24T10-00-00-cccc-3.jsonl"
        try write("{\"type\":\"session_meta\",\"payload\":{\"id\":\"cccc-3\",\"cwd\":\"\(old)\"}}\n{\"type\":\"turn\"}\n", rollout)
        let (plan, _) = try moveSession("codex", to: new)
        #expect(plan.claudeFrom == nil)
        #expect(plan.codexRollout?.hasSuffix(rollout) == true)
        let text = try #require(read(rollout))
        #expect(text == "{\"payload\":{\"cwd\":\"\(new)\",\"id\":\"cccc-3\"},\"type\":\"session_meta\"}\n{\"type\":\"turn\"}\n", "\(text)")
        #expect(info("codex")?.resumeCommand == "cd \(new) && codex resume cccc-3")
    }

    @Test func theSameFolderByAnotherNameIsAMove() throws {
        // A folder renamed, its old name a link to it now: the session's
        // conversation is under the old name's project.
        let renamed = root.appendingPathComponent("work/renamed").path
        let link = root.appendingPathComponent("work/old_name").path
        try FileManager.default.createDirectory(atPath: renamed, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: renamed)
        add("linked", .claude, in: link, resume: "aaaa")
        add("other", .claude, in: renamed, resume: nil)
        let oldKey = FolderMove.claudeKey(link)
        try write("{\"type\":\"user\"}\n", ".claude/projects/\(oldKey)/aaaa.jsonl")

        let (plan, _) = try moveSession("linked", to: renamed)
        #expect(plan.claudeFrom == oldKey)
        #expect(plan.claudeTo == FolderMove.claudeProjectKey(renamed))
        #expect(plan.claudeFrom != plan.claudeTo)
        #expect(read(project(renamed) + "aaaa.jsonl") != nil)
        #expect(!exists(".claude/projects/\(oldKey)/aaaa.jsonl"))
        #expect(info("linked")?.cwd == renamed)

        // The other way, to the link: Claude Code sees the same folder, so
        // only the record changes.
        let (back, outcome) = try moveSession("other", to: link)
        #expect(back.claudeFrom == back.claudeTo)
        #expect(!outcome.done.contains { $0.hasPrefix("Claude") }, "\(outcome)")
        #expect(info("other")?.cwd == link)
    }

    @Test func foldersItCantBeGivenAreRefused() throws {
        add("here", .claude, in: old, resume: nil)
        let here = try #require(info("here"))
        #expect(throws: FolderMoveError.sameFolder(old)) { try FolderMove(target: old, home: home).plan(here, resumeID: nil) }
        #expect(throws: FolderMoveError.sameFolder(old)) { try FolderMove.checkFolder(old + "/", from: old) }
        #expect(throws: FolderMoveError.notAbsolute("work/new")) { try FolderMove.checkFolder("work/new", from: old) }
        #expect(throws: FolderMoveError.missing(new + "/gone")) { try FolderMove.checkFolder(new + "/gone", from: old) }
        try write("x", "file")
        let file = home.appendingPathComponent("file").path
        #expect(throws: FolderMoveError.notAFolder(file)) { try FolderMove.checkFolder(file, from: old) }
        #expect(try FolderMove.checkFolder(" \(new)/ ", from: old) == new, "trimmed, without its trailing slash")
        #expect(FolderMoveError.notAbsolute("x").localizedDescription == "x is not a full path (one from /).")
    }

    @Test func aMoveWhoseConversationsNameIsTakenChangesNothing() throws {
        try claudeFixture(shared: false)
        try write("{\"other\":true}\n", project(new) + "aaaa.jsonl")
        let before = snapshot()
        #expect(throws: FolderMoveError.taken(home.appendingPathComponent(project(new) + "aaaa.jsonl").path)) {
            try self.moveSession("moving", to: self.new)
        }
        #expect(snapshot() == before, "nothing moved or deleted")
    }

    @Test func aPlanChangesNothing() throws {
        try claudeFixture(shared: true)
        try write("- [Notes](notes.md) — new\n", project(new) + "memory/MEMORY.md")
        try write("new notes", project(new) + "memory/notes.md")
        add("codex", .codex, in: old, resume: "cccc-3")
        try write("{\"type\":\"session_meta\",\"payload\":{\"id\":\"cccc-3\",\"cwd\":\"\(old)\"}}\n", ".codex/sessions/2026/11/24/rollout-x-cccc-3.jsonl")

        let before = snapshot()
        let move = FolderMove(target: new, home: home)
        for session in sessions {
            let plan = try move.plan(session, resumeID: resumes[session.id])
            #expect(!FolderMove.describe(plan).isEmpty)
        }
        let plan = try move.plan(try #require(info("moving")), resumeID: "aaaa")
        #expect(plan.claudeFiles == ["aaaa.jsonl", "aaaa"])
        #expect(plan.memoryRenames.count == 1)
        #expect(plan.claudeConfigEntry)
        #expect(plan.session.cwd == new && plan.session.resumeCommand == "cd \(new) && claude --resume aaaa", "the record as it will be")
        #expect(snapshot() == before)
    }
}
}

// A native session moved to another working directory mid-life (Session
// details' Working Directory…, `POST /api/sessions/<id>/folder`), under the
// real agent-wrapper with fake-claude as its claude: its wrapper ended, its
// transcript moved and its project's memory copied to the new folder's project,
// its record pointed there, and a new wrapper started there on the same
// conversation. fake-claude resumes a conversation only where Claude Code
// looks for it (the new folder's project), so each reply being the turn
// after the last says the conversation came along. Then a restart of the
// server: the session comes back with all of it still in the new folder,
// its wrapper dials back, and the conversation carries on there.

import ClaudeTranscript
import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    /// Claude Code's project folder for `folder` under the server's Claude
    /// folder, named as fake-claude names it: every UTF-16 unit but an
    /// ASCII letter or digit "-" (the test's folders have no links).
    private func claudeProject(_ folder: String) -> URL {
        let name = String(decoding: folder.utf16.map { unit -> UInt16 in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: unit
            default: 0x2D
            }
        }, as: UTF16.self)
        return root.appendingPathComponent("native-claude/projects", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// The session as the sessions' store keeps it.
    private func stored(_ id: String) throws -> StoredSession? {
        let rows = try SessionStore(path: VisorServer.storeURL.path).rows()
        guard let row = rows.first(where: { $0.id == id }) else { return nil }
        return try JSONDecoder().decode(StoredSession.self, from: Data(row.stored.utf8))
    }

    @Test func aNativeSessionMovedToAnotherFolderComesBackThereAfterARestart() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        // With a space, as a Mac's folders often have.
        let new = root.appendingPathComponent("work/new project", isDirectory: true).path
        try FileManager.default.createDirectory(atPath: new, withIntermediateDirectories: true)
        try await start()
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Folder move", skipPermissions: true))
        var record = try #require(await eventually { server.session(session) }, "the session started")
        // The folder the server gave it: its own, under the Sessions folder.
        let old = record.info.cwd
        client.send(.subscribe(session: session))

        // 1. Its agent under the wrapper in the old folder.
        _ = try await turn(session, says: "in the old folder", turn: 1)
        let first = try #require(await dialledIn(session), "the wrapper dialled the driver\n\(said)")
        let conversation = server.nativeConversation(of: record)
        try #require(!conversation.isEmpty, "the conversation its wrapper said\n\(said)")
        let oldProject = claudeProject(old)
        let newProject = claudeProject(new)
        let projects = (try? FileManager.default.subpathsOfDirectory(atPath: root.appendingPathComponent("native-claude/projects").path)) ?? []
        try #require(exists(oldProject.appendingPathComponent(conversation + ".jsonl")),
                     "the transcript in the old folder's project, \(oldProject.path): \(projects)\n\(said)")
        // The project's memory, as Claude Code keeps it.
        let memory = oldProject.appendingPathComponent("memory", isDirectory: true)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        try "- [Notes](notes.md) — the project's\n".write(to: memory.appendingPathComponent("MEMORY.md"), atomically: true, encoding: .utf8)
        try "the project's notes".write(to: memory.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)

        // 2. Moved, as Session details' Working Directory… asks.
        var body = Envelope(type: "folder")
        body.session = session
        body.path = new
        let answer = try await client.post("/sessions/\(session)/folder", body)
        #expect(Envelope.decode(answer)?.sessions?.first?.cwd == new, "answered with the session there: \(answer)")
        #expect(await gone(first.pid), "its wrapper in the old folder ended")
        #expect(record.info.cwd == new)
        #expect(exists(newProject.appendingPathComponent(conversation + ".jsonl")), "the transcript in the new folder's project\n\(said)")
        #expect(!exists(oldProject.appendingPathComponent(conversation + ".jsonl")), "and not in the old one")
        #expect((try? String(contentsOf: newProject.appendingPathComponent("memory/notes.md"), encoding: .utf8)) == "the project's notes",
                "the memory copied with it")
        #expect((try? String(contentsOf: memory.appendingPathComponent("notes.md"), encoding: .utf8)) == "the project's notes",
                "and kept in the old folder's project")
        let moved = try #require(await dialledIn(session), "a new wrapper dialled the driver\n\(said)")
        #expect(moved.pid != first.pid)
        #expect(server.isDialIn(record) && record.info.placement == .host, "under the wrapper, this computer's")
        let second = try await turn(session, says: "in the new folder", turn: 2)
        #expect(wentThroughItsStates(second), "the new wrapper's turn: \(second)\n\(said)")
        let expected = "cd '\(new)' && claude --resume \(conversation)"
        #expect(record.info.resumeCommand == expected, "\(record.info.resumeCommand ?? "none")")
        print("visor-e2e: moved \(session) from \(old) to \(new): conversation \(conversation), wrapper \(first.pid) → \(moved.pid)")

        // 3. A restart of the server: back with it all in the new folder.
        try await restartServer()
        record = try #require(server.session(session), "the session read back")
        #expect(record.info.cwd == new, "its record points at the new folder: \(record.info.cwd)")
        #expect(record.info.resumeCommand == expected, "\(record.info.resumeCommand ?? "none")")
        let kept = try #require(try stored(session), "in the sessions' store")
        #expect(kept.info.cwd == new && kept.info.resumeCommand == expected, "kept: \(kept.info.cwd) \(kept.info.resumeCommand ?? "none")")
        #expect(record.move?.cwd == new, "its wrapper's folder: \(record.move?.cwd ?? "none")")
        let back = try #require(await dialledIn(session), "the wrapper dialled the new server's driver\n\(said)")
        #expect(back.pid == moved.pid, "the same wrapper, in the new folder")
        client.send(.subscribe(session: session))
        let third = try await turn(session, says: "after the restart", turn: 3)
        #expect(wentThroughItsStates(third), "after the restart: \(third)\n\(said)")
        #expect(server.nativeConversation(of: record) == conversation, "the same conversation throughout")
        #expect(exists(newProject.appendingPathComponent(conversation + ".jsonl")), "its transcript still in the new folder's project")
        #expect(!exists(oldProject.appendingPathComponent(conversation + ".jsonl")), "and none in the old one")
        #expect((try? String(contentsOf: newProject.appendingPathComponent("memory/MEMORY.md"), encoding: .utf8)) == "- [Notes](notes.md) — the project's\n",
                "its memory's index intact")
        print("visor-e2e: after the restart \(session) is in \(record.info.cwd), wrapper \(back.pid), turn 3 answered on \(conversation)")
        server.stopAgent(record)
    }
}

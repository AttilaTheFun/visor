// A pi conversation a move or a backup carries goes where the other
// computer reads it back: its place names the project's path with the token
// destination resolves there, so what is written can be put back — for a
// session a person named, whose id is no UUID, as for one Visor made.

import ClaudeTranscript
import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class PiMigrationTests {
    private var root: URL!
    private var savedHome: URL!
    private var cwd: String = ""
    /// A person's own pi session: pi takes a name, not only a UUID.
    private let conversation = "my-feature-work"
    private let stamp = "2026-12-11T01-33-45-258Z"

    init() throws {
        TestPlatform.install()
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("visor-pi-migration-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: String(cString: try #require(realpath(made.path, nil))), isDirectory: true)
        savedHome = ClaudeSessionFiles.home
        ClaudeSessionFiles.home = root
        cwd = root.appendingPathComponent("app").path
        try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
    }

    isolated deinit {
        ClaudeSessionFiles.home = savedHome
        try? FileManager.default.removeItem(at: root)
    }

    /// pi's file for the conversation, under the folder pi keeps that
    /// folder's sessions in: `sessions/--<its path>--/<stamp>_<id>.jsonl`.
    private func writeSession() throws -> URL {
        let folder = SessionCatalog.piRoot().appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent(SessionCatalog.piProjectDirectoryName(for: cwd), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(stamp)_\(conversation).jsonl")
        try Data(#"{"type":"session","id":"\#(conversation)","cwd":"\#(cwd)"}"#.utf8).write(to: file)
        return file
    }

    /// The place it is carried at is the place it is put back at: the token,
    /// not this computer's folder name, and the very file it came from.
    @Test func testThePlaceAPiFileIsCarriedAtIsWhereItIsPutBack() throws {
        let file = try writeSession()
        let files = SessionCatalog.conversationFiles(agent: .pi, id: conversation, cwd: cwd)
        #expect(files.count == 1)
        let carried = try #require(files.first)
        #expect(carried.place == "sessions/--{project}--/\(stamp)_\(conversation).jsonl")
        #expect(carried.url.path == file.path)
        #expect(!carried.folder)
        #expect(SessionCatalog.destination(of: carried.place, agent: .pi, cwd: cwd, resume: conversation)?.path == file.path)
        // The folder under its own name here is no place: that name is this
        // computer's, and the other computer's is its own.
        let resolved = "sessions/\(SessionCatalog.piProjectDirectoryName(for: cwd))/\(stamp)_\(conversation).jsonl"
        #expect(SessionCatalog.destination(of: resolved, agent: .pi, cwd: cwd, resume: conversation) == nil)
    }

    /// What a move or a backup carries of it is taken here, not refused:
    /// neither the place nor an id pi allows and a UUID's shape does not.
    @Test func testAMoveOfAPiConversationIsTaken() throws {
        let file = try writeSession()
        let carried = try #require(SessionCatalog.conversationFiles(agent: .pi, id: conversation, cwd: cwd).first)
        // A file's id in an offer is the server's own (VisorServer+Migration:
        // `conversation-0`), not the agent's name for it.
        let id = "conversation-0"
        #expect(VisorServer.unsafeOffer(move(files: [MigrationFile(id: id, place: carried.place, size: 0, packed: false)])) == nil)
        // The place it would not accept, to see the check is not a pass for
        // everything: a pi file under a folder's own name is refused.
        let resolved = "sessions/\(SessionCatalog.piProjectDirectoryName(for: cwd))/\(file.lastPathComponent)"
        #expect(VisorServer.unsafeOffer(move(files: [MigrationFile(id: id, place: resolved, size: 0, packed: false)])) != nil)
    }

    private func move(files: [MigrationFile]) -> MigrationOffer {
        let info = SessionInfo(id: "S", agent: .pi, cwd: cwd, title: "Pi", created: 0)
        return MigrationOffer(token: "t", from: "Elsewhere", session: info, resumeID: conversation, home: root.path, files: files)
    }
}
}

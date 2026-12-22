// PrivateFile: a file written whole at its mode from its first byte, in
// place of the old one, with nothing left beside it.

import Foundation
import Testing
import VisorSystem

extension ServerTests {
@Suite final class PrivateFileTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("private-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private var leftovers: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.contains(".visor-") }
    }

    /// A new file is its owner's alone, whatever the umask leaves.
    @Test func aNewFileIsItsOwnersAlone() throws {
        let file = folder.appendingPathComponent("jobs.json")
        let before = umask(0o022)
        defer { umask(before) }
        try PrivateFile.save(Data("{}".utf8), to: file)
        #expect(PrivateFile.mode(of: file) == 0o600)
        #expect(try String(contentsOf: file, encoding: .utf8) == "{}")
        #expect(leftovers.isEmpty, "\(leftovers)")
    }

    /// An old file is replaced whole, at the mode asked for (a file of
    /// another program's keeping its own).
    @Test func anOldFileIsReplacedAtTheModeAsked() throws {
        let file = folder.appendingPathComponent(".claude.json")
        try Data("old, and longer than the new".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let mode = try #require(PrivateFile.mode(of: file))
        #expect(mode == 0o640)
        try PrivateFile.save(Data("new".utf8), to: file, mode: mode)
        #expect(try String(contentsOf: file, encoding: .utf8) == "new")
        #expect(PrivateFile.mode(of: file) == 0o640)
        #expect(leftovers.isEmpty, "\(leftovers)")
    }

    /// Where it can't be written (no such folder), it says so, and the old
    /// file (here, none) is as it was, with nothing left beside it.
    @Test func whereItCantBeWrittenItSaysSoAndChangesNothing() throws {
        let file = folder.appendingPathComponent("missing/jobs.json")
        #expect(throws: PrivateFile.Failure.self) { try PrivateFile.save(Data("{}".utf8), to: file) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(leftovers.isEmpty, "\(leftovers)")
    }

    /// No file there: no mode.
    @Test func noFileNoMode() {
        #expect(PrivateFile.mode(of: folder.appendingPathComponent("none")) == nil)
    }
}
}

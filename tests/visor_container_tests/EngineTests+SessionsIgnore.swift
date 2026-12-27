// The Sessions folder's `.ignore` (SessionsIgnore): made at a boot when
// there's none, and never written over.

import Foundation
import Testing
import VisorContainerCore

extension EngineTests {
    @Test func searchesBelowTheSessionsFolderLeaveOutGitFolders() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let sessions = rig.root.appendingPathComponent("Sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let ignore = sessions.appendingPathComponent(".ignore")
        let engine = rig.engine(sessions: sessions.path)
        let status = await engine.start()
        #expect(status.state == .running, "\(status.errors)")
        let lines = try String(contentsOf: ignore, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(lines == [".git/"])
        _ = await engine.stop()
        try Data("mine\n".utf8).write(to: ignore)
        _ = await engine.start()
        #expect(try String(contentsOf: ignore, encoding: .utf8) == "mine\n", "one there is left as it is")
        _ = await engine.stop()
    }

    @Test func aLinkByItsNameIsNeverWrittenThrough() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sessions-ignore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: folder.path + "/.ignore", withDestinationPath: folder.path + "/elsewhere")
        SessionsIgnore.write(in: folder.path) { _ in }
        #expect(!FileManager.default.fileExists(atPath: folder.path + "/elsewhere"))
    }
}

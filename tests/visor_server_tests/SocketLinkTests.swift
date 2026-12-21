// The links to the socket file that 0.65 and 0.66 made (`~/.visor/server.sock`
// and the volume's `run/server.sock` beside the app group's): removed at the
// server's start, a link alone, and its folder once empty. A socket file
// that isn't a link (another server's, or this one's own) is never touched.

import Foundation
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class SocketLinkTests {
    @Test func theOldSocketLinksAreRemovedAndNothingElse() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-socket-links-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let placed = root.appendingPathComponent("run/server.sock").path
        let home = root.appendingPathComponent("home/.visor", isDirectory: true)
        let kept = root.appendingPathComponent("kept", isDirectory: true)
        for folder in [root.appendingPathComponent("run"), home, kept] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        _ = files.createFile(atPath: placed, contents: Data())
        let link = home.appendingPathComponent("server.sock").path
        try files.createSymbolicLink(atPath: link, withDestinationPath: placed)
        // Not a link: someone else's file, left as it is.
        let other = kept.appendingPathComponent("server.sock").path
        _ = files.createFile(atPath: other, contents: Data())

        let removed = VisorServer.removeSocketLinks([link, other, placed], besides: placed)
        #expect(removed == [link])
        #expect(!files.fileExists(atPath: home.path), "~/.visor goes once it's empty")
        #expect(files.fileExists(atPath: other) && files.fileExists(atPath: placed))
        #expect(VisorServer.removeSocketLinks([link], besides: placed).isEmpty, "nothing left to remove")
    }

    @Test func aFolderWithMoreInItStays() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-socket-links-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let home = root.appendingPathComponent(".visor", isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        _ = files.createFile(atPath: home.appendingPathComponent("notes").path, contents: Data())
        let link = home.appendingPathComponent("server.sock").path
        try files.createSymbolicLink(atPath: link, withDestinationPath: "/nowhere/server.sock")
        #expect(VisorServer.removeSocketLinks([link], besides: "/nowhere/server.sock") == [link])
        #expect(files.fileExists(atPath: home.appendingPathComponent("notes").path), "its other files stay, and the folder")
    }
}
}

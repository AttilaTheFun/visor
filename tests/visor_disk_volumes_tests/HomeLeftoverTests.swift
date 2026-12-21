// What Visor left in the home folder from before its volume: found once the
// data is on the volume (the old data folder, saying when it holds session
// folders; the old caches' folder; a log not moved; ~/.visor), each
// measured; none without the volume. Scratch folders stand in for both.

import DiskVolumes
import Foundation
import Testing

@Suite struct HomeLeftoverTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-leftovers-\(UUID().uuidString)", isDirectory: true)
    private var home: URL { root.appendingPathComponent("home", isDirectory: true) }
    private var volume: URL { root.appendingPathComponent("Visor", isDirectory: true) }

    private func write(_ text: String, _ path: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test func whatWasLeftInTheHomeFolderIsFoundAndMeasured() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
        try write("work", "Library/Application Support/Visor/Sessions/Claude/s1/notes.md")
        try write("12345", "Library/Application Support/com.example.Visor/messages.sqlite")
        try write("log", "Library/Logs/Visor-server.log")
        try write("", "Library/Logs/Another-app.log")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".visor"), withIntermediateDirectories: true)

        let folders = VisorFolders(volume: volume.path, home: home.path)
        let found = folders.homeLeftovers(bundleID: "com.example.Visor")
        let names = found.map { String($0.path.dropFirst(home.path.count)) }
        #expect(names == ["/Library/Application Support/Visor", "/Library/Application Support/com.example.Visor",
                          "/Library/Logs/Visor-server.log", "/.visor"])
        #expect(found[0].holdsSessions && found[0].bytes == 4, "its session folders said, and measured")
        #expect(!found[1].holdsSessions && found[1].bytes == 5)
        #expect(found[2].bytes == 3)

        #expect(VisorFolders(volume: nil, home: home.path).homeLeftovers(bundleID: "com.example.Visor").isEmpty,
                "without the volume the home folder is where the data is")
    }

    @Test func anOldDataFolderWithNoSessionsHoldsNone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
        try write("", "Library/Application Support/Visor/Sessions/.DS_Store")
        let found = VisorFolders(volume: volume.path, home: home.path).homeLeftovers(bundleID: "com.example.Visor", measuring: false)
        #expect(found.count == 1 && !found[0].holdsSessions && found[0].bytes == 0)
    }
}

import DiskVolumes
import Foundation
import Testing

/// Visor's own folder in tmp/, emptied at the app's start: nothing outside
/// it is touched.
struct TemporaryFolderTests {
    /// A volume with Visor's folder in its tmp/, other programs' files
    /// beside it, and a folder elsewhere for links to lead to.
    struct Place {
        let root: URL
        var volume: URL { root.appendingPathComponent("volume", isDirectory: true) }
        var outside: URL { root.appendingPathComponent("outside", isDirectory: true) }
        var folders: VisorFolders { VisorFolders(volume: volume.path, home: root.path) }
        var own: URL { volume.appendingPathComponent("tmp/\(VisorFolders.temporaryName)", isDirectory: true) }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("temporary-\(UUID().uuidString)", isDirectory: true)
            try write("volume/tmp/notes/one.txt")
            try write("volume/tmp/two.txt")
            try write("outside/kept.txt")
        }

        func write(_ path: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }

        func link(_ url: URL, to other: URL) throws {
            try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: other.path)
        }

        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }

        /// What other programs keep in tmp/, and what is elsewhere.
        var othersStay: Bool { exists("volume/tmp/notes/one.txt") && exists("volume/tmp/two.txt") && exists("outside/kept.txt") }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func onlyVisorsOwnFolderIsEmptied() throws {
        let place = try Place()
        defer { place.remove() }
        let name = VisorFolders.temporaryName
        try place.write("volume/tmp/\(name)/update/Visor.app/Contents/Info.plist")
        try place.write("volume/tmp/\(name)/photo.jpg")
        let folder = try #require(place.folders.temporaryFolder)
        #expect(folder.url.path == place.own.path)
        let outcome = folder.emptied()
        #expect(outcome == .init(removed: 2, problems: []))
        #expect(outcome.words(folder.url)?.contains("2 items removed") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.own.path).isEmpty)
        #expect(place.othersStay)
    }

    @Test func itIsMadeWhereItIsMissingAndNothingIsSaid() throws {
        let place = try Place()
        defer { place.remove() }
        let folder = try #require(place.folders.temporaryFolder)
        let outcome = folder.emptied()
        #expect(outcome.words(folder.url) == nil)
        #expect(place.exists("volume/tmp/\(VisorFolders.temporaryName)"))
        #expect(place.othersStay)
    }

    @Test func aLinkInsideGoesAndWhatItLeadsToStays() throws {
        let place = try Place()
        defer { place.remove() }
        try place.write("volume/tmp/\(VisorFolders.temporaryName)/deep/file")
        try place.link(place.own.appendingPathComponent("link"), to: place.outside)
        try place.link(place.own.appendingPathComponent("deep/link"), to: place.outside)
        try place.link(place.own.appendingPathComponent("broken"), to: place.root.appendingPathComponent("none"))
        #expect(try #require(place.folders.temporaryFolder).emptied() == .init(removed: 3, problems: []))
        #expect(place.othersStay)
    }

    @Test func aFolderThatIsALinkIsNotEmptied() throws {
        let place = try Place()
        defer { place.remove() }
        try place.link(place.own, to: place.outside)
        let outcome = try #require(place.folders.temporaryFolder).emptied()
        #expect(outcome.removed == 0 && outcome.problems.count == 1)
        #expect(place.othersStay)
    }

    @Test func aTmpThatIsALinkIsNotEmptied() throws {
        let place = try Place()
        defer { place.remove() }
        try place.write("outside/\(VisorFolders.temporaryName)/kept.txt")
        try FileManager.default.removeItem(at: place.volume.appendingPathComponent("tmp"))
        try place.link(place.volume.appendingPathComponent("tmp"), to: place.outside)
        let outcome = try #require(place.folders.temporaryFolder).emptied()
        #expect(outcome.removed == 0 && outcome.problems.count == 1)
        #expect(place.exists("outside/\(VisorFolders.temporaryName)/kept.txt"))
    }

    @Test func anotherDiskMountedInsideIsLeftAlone() throws {
        let place = try Place()
        defer { place.remove() }
        let name = VisorFolders.temporaryName
        try place.write("volume/tmp/\(name)/image/mounted/kept.txt")
        try place.write("volume/tmp/\(name)/image/gone.txt")
        try place.write("volume/tmp/\(name)/gone.txt")
        let folder = TemporaryFolder(volume: place.volume, path: ["tmp", name], disk: { $0.hasSuffix("/mounted") ? $1 + 1 : $1 })
        let outcome = folder.emptied()
        #expect(outcome.removed == 1)
        #expect(outcome.problems.count == 1 && outcome.problems[0].hasSuffix("/image/mounted (another disk)"))
        #expect(place.exists("volume/tmp/\(name)/image/mounted/kept.txt"))
        #expect(!place.exists("volume/tmp/\(name)/image/gone.txt") && !place.exists("volume/tmp/\(name)/gone.txt"))
    }

    @Test func theFolderOnAnotherDiskIsNotEmptied() throws {
        let place = try Place()
        defer { place.remove() }
        let name = VisorFolders.temporaryName
        try place.write("volume/tmp/\(name)/kept.txt")
        let outcome = TemporaryFolder(volume: place.volume, path: ["tmp", name], disk: { $0.hasSuffix("/tmp") ? $1 + 1 : $1 }).emptied()
        #expect(outcome.removed == 0 && outcome.problems.count == 1)
        #expect(place.exists("volume/tmp/\(name)/kept.txt"))
    }

    /// The first start after 0.116: what that version left in tmp/ goes, by
    /// name; a later start touches nothing of those names.
    @Test func whatAnOlderVersionLeftGoesOnceByName() throws {
        let place = try Place()
        defer { place.remove() }
        let export = "visor-export-" + UUID().uuidString, dropped = "dropped-" + UUID().uuidString
        func leave() throws {
            try place.write("volume/tmp/update/Visor.app/Contents/Info.plist")
            try place.write("volume/tmp/\(export)/Session.visorsession")
            try place.write("volume/tmp/\(dropped)/photo.jpg")
        }
        try leave()
        for others in ["update/notes.txt", "visor-export-notes/a", "dropped-frames/a", "attachments/a"] { try place.write("volume/tmp/" + others) }
        let folder = try #require(place.folders.temporaryFolder)
        #expect(folder.emptied() == .init(older: 3))
        #expect(!place.exists("volume/tmp/update/Visor.app") && !place.exists("volume/tmp/\(export)") && !place.exists("volume/tmp/\(dropped)"))
        for others in ["update/notes.txt", "visor-export-notes/a", "dropped-frames/a", "attachments/a"] { #expect(place.exists("volume/tmp/" + others)) }
        #expect(place.othersStay)
        try leave()
        #expect(folder.emptied() == .init())
        #expect(place.exists("volume/tmp/update/Visor.app/Contents/Info.plist") && place.exists("volume/tmp/\(export)"))
    }

    @Test func anOlderVersionsUpdateFolderThatIsALinkIsLeft() throws {
        let place = try Place()
        defer { place.remove() }
        try place.write("outside/Visor.app/kept.txt")
        try place.link(place.volume.appendingPathComponent("tmp/update"), to: place.outside)
        #expect(try #require(place.folders.temporaryFolder).emptied() == .init())
        #expect(place.exists("outside/Visor.app/kept.txt") && place.othersStay)
    }
}

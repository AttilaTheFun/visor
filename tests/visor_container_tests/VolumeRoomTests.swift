import Foundation
import Synchronization
import Testing
@testable import VisorContainerCore

struct VolumeRoomTests {
    private static let gb = 1_000_000_000

    private final class Told: Sendable {
        let free = Mutex(500 * VolumeRoomTests.gb)
        let words = Mutex<[String]>([])
        let measures = Mutex(0)
        let now = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    }

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("room-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func watch(_ told: Told, _ folder: URL) -> VolumeRoomWatch {
        VolumeRoomWatch(volume: folder, file: folder.appendingPathComponent("volume-room.json"),
                        space: { _ in (told.free.withLock { $0 }, 1000 * Self.gb) },
                        measure: {
                            told.measures.withLock { $0 += 1 }
                            return [.init(name: "Sources", bytes: 90 * Self.gb), .init(name: "disks set aside", bytes: 307 * Self.gb, deletable: true),
                                    .init(name: "tmp", bytes: 1 * Self.gb), .init(name: "the Sessions container's disk", bytes: 200 * Self.gb),
                                    .init(name: "Caches", bytes: 0)]
                        },
                        tell: { words in told.words.withLock { $0.append(words) } }, log: { _ in }, now: { told.now.withLock { $0 } })
    }

    @Test func aLowVolumeIsSaidOnceEachTimeItRunsLow() async throws {
        let folder = try scratch(), told = Told()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("volume-room.json")
        let watch = watch(told, folder)
        func look(_ free: Int, _ watch: VolumeRoomWatch) async -> Int {
            told.free.withLock { $0 = free * Self.gb }
            await watch.look()
            return told.words.withLock { $0.count }
        }
        #expect(await look(100, watch) == 0, "a tenth is not under a tenth")
        #expect(told.measures.withLock { $0 } == 0, "nothing measured while there's room")
        #expect(await look(47, watch) == 1)
        let said = try #require(told.words.withLock { $0.first })
        #expect(said.contains("47 GB of 1 TB free") && said.contains("disks set aside (up to 307 GB), the Sessions container's disk (up to 200 GB), Sources (up to 90 GB)."), "\(said)")
        #expect(said.contains("You can delete disks set aside in Visor's Settings") && !said.contains("tmp"), "\(said)")
        #expect(VolumeRoom.kept(at: file)?.parts.map(\.name) == ["disks set aside", "the Sessions container's disk", "Sources", "tmp"])
        #expect(await look(40, watch) == 1, "lower still: not again")
        #expect(await look(110, watch) == 1, "between the two marks: still low")
        #expect(VolumeRoom.kept(at: file)?.free == 110 * Self.gb, "Settings has it as it is")
        #expect(await look(90, watch) == 1)
        #expect(told.measures.withLock { $0 } == 1)
        told.now.withLock { $0 += 25 * 3600 }
        #expect(await look(90, watch) == 1)
        #expect(told.measures.withLock { $0 } == 2, "measured again a day after")
        // Visor started again.
        let next = self.watch(told, folder)
        #expect(await look(80, next) == 1, "over a restart too")
        #expect(await look(130, next) == 1)
        #expect(VolumeRoom.kept(at: file) == nil)
        #expect(await look(60, next) == 2, "it ran low again")
    }

    @Test func aFoldersSizeIsItsBlocksEachFileOnce() throws {
        let folder = try scratch(), files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        let inside = folder.appendingPathComponent("a/b", isDirectory: true)
        try files.createDirectory(at: inside, withIntermediateDirectories: true)
        let file = inside.appendingPathComponent("one")
        try Data(repeating: 7, count: 1 << 20).write(to: file)
        try files.linkItem(at: file, to: folder.appendingPathComponent("second-name"))
        let outside = try scratch()
        defer { try? files.removeItem(at: outside) }
        try Data(repeating: 7, count: 4 << 20).write(to: outside.appendingPathComponent("big"))
        try files.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: outside)
        let sparse = folder.appendingPathComponent("sparse")
        #expect(files.createFile(atPath: sparse.path, contents: nil))
        #expect(truncate(sparse.path, 1 << 30) == 0)
        let size = FolderSize.allocated(folder, on: folder)
        #expect(size >= 1 << 20 && size < 2 << 20, "\(size)")
        #expect(FolderSize.allocated(folder.appendingPathComponent("none"), on: folder) == 0)
        #expect(FolderSize.allocated(URL(fileURLWithPath: "/proc/self/status"), on: folder) == 0, "another volume's")
    }

    @Test func thePartsAreTheContainersDisksAndTheFoldersThere() throws {
        let volume = try scratch(), files = FileManager.default
        defer { try? files.removeItem(at: volume) }
        let layout = ContainerLayout(root: volume.appendingPathComponent("Containers", isDirectory: true))
        let admin = ContainerLayout(root: layout.root, container: ContainerLayout.admin)
        let image = AssetsTests.image, other = try #require(ImageDigest("sha256:" + String(repeating: "cd", count: 32)))
        func put(_ url: URL, _ mib: Int) throws {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: mib << 20).write(to: url)
        }
        try put(layout.rootfs, 1)
        try put(admin.keptDisk(image: image, gib: 64).file, 2)
        try put(layout.template(image: image), 3)
        try put(layout.template(image: other), 4)
        try put(volume.appendingPathComponent("tmp/other/file"), 5)
        func sizes(_ used: [(image: ImageDigest, gib: Int)]?) -> [String: Int] {
            let parts = VolumeParts(layout: layout, folders: [("tmp", volume.appendingPathComponent("tmp"))], used: { used }).measured()
            return Dictionary(uniqueKeysWithValues: parts.map { ($0.name, $0.bytes >> 20) })
        }
        #expect(sizes([(image, 64)]) == ["the Sessions container's disk": 1, "the Admin container's disk": 0, "disks set aside": 2, "copies of earlier images": 4, "tmp": 5])
        #expect(sizes(nil)["copies of earlier images"] == 0, "an image that can't be told may be the one")
    }
}

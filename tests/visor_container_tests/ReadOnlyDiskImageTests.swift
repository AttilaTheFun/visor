// The cheap ext4 superblock check (ReadOnlyDiskFile.ext4Problem), on made-up
// superblocks: a sound image passes; one with no ext4 magic, too small for a
// superblock, not closed cleanly, cut short, or with a strange block size is
// refused with its own reason.

import Foundation
import Testing
@testable import VisorContainerCore

@Suite struct ReadOnlyDiskImageTests {
    private func image(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ro-img-\(UUID().uuidString.prefix(8)).ext4")
        try data.write(to: url)
        return url
    }

    @Test func aSoundImagePasses() throws {
        let url = try image(ExtFourImage.sound(fileBytes: 4096))  // 4 × 1 KiB = the file
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(ReadOnlyDiskFile().ext4Problem(path: url.path) == nil)
    }

    @Test func noExt4MagicIsRefused() throws {
        let url = try image(ExtFourImage.data(fileBytes: 4096, magic: 0, blocks: 4))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(ReadOnlyDiskFile().ext4Problem(path: url.path) == "not an ext4 disk image")
    }

    @Test func aFileTooSmallForASuperblockIsRefused() throws {
        let url = try image(Data(count: 1500))  // no room for a superblock at 1024…2048
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(ReadOnlyDiskFile().ext4Problem(path: url.path) == "not an ext4 disk image")
    }

    @Test func notClosedCleanlyIsRefused() throws {
        let url = try image(ExtFourImage.data(fileBytes: 4096, blocks: 4, incompat: 0x0004))  // needs-recovery
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(ReadOnlyDiskFile().ext4Problem(path: url.path)
                == "the disk image wasn't closed cleanly; make it again or unmount it properly")
    }

    @Test func cutShortIsRefused() throws {
        let url = try image(ExtFourImage.data(fileBytes: 4096, blocks: 100))  // says 100 KiB, holds 4 KiB
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(ReadOnlyDiskFile().ext4Problem(path: url.path) == "the disk image is cut short")
    }

    @Test func aStrangeBlockSizeIsntTakenAsExt4() throws {
        let url = try image(ExtFourImage.data(fileBytes: 4096, logBlockSize: 10, blocks: 1))  // 1 MiB blocks
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(ReadOnlyDiskFile().ext4Problem(path: url.path) == "not an ext4 disk image")
    }

    @Test func a64bitBlockCountThatFitsPasses() throws {
        // 64bit feature set, blocks in the low half only, filling the file.
        let url = try image(ExtFourImage.data(fileBytes: 8192, blocks: 8, incompat: 0x0080))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(ReadOnlyDiskFile().ext4Problem(path: url.path) == nil)
    }
}

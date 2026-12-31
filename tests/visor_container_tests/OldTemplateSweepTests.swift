import Foundation
import Synchronization
import Testing
@testable import VisorContainerCore

/// Old copies go a day after an update: never one that a container, its disk
/// or a disk set aside needs, nor the one before.
struct OldTemplateSweepTests {
    private final class Setting: Sendable {
        let containers: Mutex<[OldTemplateSweep.Container]>
        let now = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        let lines = Mutex<[String]>([])
        init(_ containers: [OldTemplateSweep.Container]) { self.containers = Mutex(containers) }
    }

    private static func image(_ digit: String) -> ImageDigest { ImageDigest("sha256:" + String(repeating: digit, count: 64))! }

    private struct Rig {
        let layout: ContainerLayout
        let setting: Setting
        var admin: ContainerLayout { ContainerLayout(root: layout.root, container: ContainerLayout.admin) }

        func sweep(remove: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) -> OldTemplateSweep {
            OldTemplateSweep(layout: layout, containers: { [setting] in setting.containers.withLock { $0 } },
                             log: { [setting] line in setting.lines.withLock { $0.append(line) } }, now: { [setting] in setting.now.withLock { $0 } }, remove: remove)
        }
        func later(_ hours: Double) { setting.now.withLock { $0 += hours * 3600 } }
        /// The copy of image `digit`, unpacked `age` hours ago.
        func unpack(_ digit: String, age: Double = 0) throws {
            let file = layout.template(image: image(digit))
            try FileManager.default.createDirectory(at: layout.journaledTemplates, withIntermediateDirectories: true)
            try Data(digit.utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000 - age * 3600)], ofItemAtPath: file.path)
        }
        func disk(_ digit: String, of container: ContainerLayout) throws {
            try FileManager.default.createDirectory(at: container.ownFolder, withIntermediateDirectories: true)
            try Data("disk".utf8).write(to: container.rootfs)
            try RootfsRecord(image: image(digit).value, template: layout.template(image: image(digit)).lastPathComponent).write(container.rootfsRecord)
        }
        func set(_ digit: String?, admin: String, adminOn: Bool = true) {
            setting.containers.withLock {
                $0 = [.init(folder: "sessions", enabled: true, image: digit.map(image), gib: 64), .init(folder: "admin", enabled: adminOn, image: image(admin), gib: 64)]
            }
        }
        /// The copies there, by their image's digit.
        var there: String {
            ((try? FileManager.default.contentsOfDirectory(atPath: layout.journaledTemplates.path)) ?? []).map { String($0.prefix(1)) }.sorted().joined()
        }
    }

    private func rig() throws -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)", isDirectory: true)
        let rig = Rig(layout: ContainerLayout(root: root), setting: Setting([]))
        for (digit, age) in [("1", 90.0), ("2", 60), ("3", 30), ("4", 0)] { try rig.unpack(digit, age: age) }
        try rig.disk("4", of: rig.layout)
        try rig.disk("4", of: rig.admin)
        rig.set("4", admin: "4")
        return rig
    }

    @Test func aDayAfterAnUpdateAllButTheOneBeforeGo() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.layout.root) }
        let plain = rig.layout.templates.appendingPathComponent(rig.layout.template(image: Self.image("3")).lastPathComponent)
        try Data("no journal".utf8).write(to: plain)
        await rig.sweep().look()
        rig.later(23)
        await rig.sweep().look()
        #expect(rig.there == "1234" && rig.setting.lines.withLock { $0.isEmpty }, "not within the day")
        rig.later(2)
        await rig.sweep().look()
        #expect(rig.there == "34", "the newest of the others is taken for the one before")
        #expect(!FileManager.default.fileExists(atPath: plain.path), "one without a journal is never cloned again")
        #expect(rig.setting.lines.withLock { $0.filter { $0.contains("removed the copy") }.count } == 3, "each by its name")
        // It has the name of the one in use, which stays: the line says which went.
        #expect(rig.setting.lines.withLock { $0.filter { $0.contains(plain.lastPathComponent) }.map { $0.contains("(without a journal)") } } == [true])
        #expect(rig.setting.lines.withLock { $0.filter { $0.contains("(with a journal)") }.count } == 2)

        // An update, the admin container's image some hours after: both ways back stay.
        try rig.unpack("5")
        try rig.unpack("6")
        rig.set("5", admin: "4")
        await rig.sweep().look()
        rig.later(3)
        rig.set("5", admin: "6")
        await rig.sweep().look()
        rig.later(25)
        await rig.sweep().look()
        #expect(rig.there == "3456", "neither has started on its new image")
        try rig.disk("5", of: rig.layout)
        await rig.sweep().look()
        #expect(rig.there == "3456", "one hasn't")
        try rig.disk("6", of: rig.admin)
        await rig.sweep().look()
        #expect(rig.there == "456", "4 was in use before both")
        // Back on the one before: its copy is there, and in use again.
        rig.set("4", admin: "4")
        await rig.sweep().look()
        rig.later(25)
        try rig.disk("4", of: rig.layout)
        try rig.disk("4", of: rig.admin)
        await rig.sweep().look()
        #expect(rig.there == "456")
    }

    /// Each is said as it goes, and one that can't go doesn't keep the rest.
    @Test func oneThatCantBeRemovedDoesntKeepTheRest() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.layout.root) }
        try rig.unpack("0", age: 100)
        await rig.sweep().look()
        rig.later(25)
        await rig.sweep(remove: { file in
            if file.lastPathComponent.hasPrefix("1") { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: file)
        }).look()
        #expect(rig.there == "134")
        let lines = rig.setting.lines.withLock { $0 }
        #expect(lines.count == 3 && lines[0].contains("removed the copy 0000") && lines[1].contains("1111") && lines[1].contains("wasn't removed")
            && lines[2].contains("removed the copy 2222"), "\(lines)")
        await rig.sweep().look()
        #expect(rig.there == "34", "tried again at the next look")
    }

    @Test func whatADiskWasMadeFromStays() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.layout.root) }
        // The admin container is off, on an older disk; and one of the Sessions container's is set aside.
        try rig.disk("1", of: rig.admin)
        rig.set("4", admin: "4", adminOn: false)
        let kept = rig.layout.keptRecoveryDisk(image: Self.image("2"), gib: 64).file
        try FileManager.default.createDirectory(at: rig.layout.keptFolder, withIntermediateDirectories: true)
        try Data("aside".utf8).write(to: kept)
        try rig.unpack("0", age: 100)
        await rig.sweep().look()
        rig.later(25)
        await rig.sweep().look()
        #expect(rig.there == "1234", "only what nothing was made from went")
        #expect(FileManager.default.fileExists(atPath: kept.path) && FileManager.default.fileExists(atPath: rig.admin.rootfs.path))
    }

    @Test func nothingGoesWhereSomethingCantBeTold() async throws {
        for trouble in ["no record", "a disk set aside with an odd name", "an image not known"] {
            let rig = try rig()
            defer { try? FileManager.default.removeItem(at: rig.layout.root) }
            await rig.sweep().look()
            rig.later(25)
            switch trouble {
            case "no record":
                rig.set("4", admin: "4", adminOn: false)
                try Data("{}".utf8).write(to: rig.admin.rootfsRecord)
            case "an image not known": rig.set(nil, admin: "4")
            default:
                try FileManager.default.createDirectory(at: rig.admin.keptFolder, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: rig.admin.keptFolder.appendingPathComponent("mine.ext4"))
            }
            await rig.sweep().look()
            #expect(rig.there == "1234", "\(trouble)")
        }
    }
}

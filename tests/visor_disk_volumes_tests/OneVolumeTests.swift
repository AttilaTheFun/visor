// One Visor volume (decided 13 Dec 2026): made at a fixed size chosen once
// (its reserve and quota alike, 256 GB unless asked, up to the disk's free
// space less the Mac's margin), as the person, Spotlight off; removed by its
// UUID alone, when asked; and its top-level folders made and left out of
// Time Machine.

import DiskVolumes
import Foundation
import Testing

@Suite struct OneVolumeTests {
    /// The fixture VM's disks with a roomier boot container: 1 TB, 700 GB free.
    private func roomy() throws -> DiskSurvey {
        var survey = try Disks.fresh()
        survey.containers[0].capacity = 1000 * ByteSize.gigabyte
        survey.containers[0].free = 700 * ByteSize.gigabyte
        return survey
    }

    @Test func itsSizeIsUpToTheFreeSpaceLessTheMacsMargin() throws {
        let container = try roomy().containers[0]
        #expect(VisorVolumeSize.hostMargin(capacity: container.capacity) == 100 * ByteSize.gigabyte, "a tenth of a 1 TB disk")
        #expect(VisorVolumeSize.hostMargin(capacity: 256 * ByteSize.gigabyte) == 64 * ByteSize.gigabyte, "64 GB at least")
        #expect(VisorVolumeSize.maximum(in: container) == 600 * ByteSize.gigabyte)
        #expect(VisorVolumeSize.suggested(in: container) == 256 * ByteSize.gigabyte)
        #expect(VisorVolumeSize.refusal(256 * ByteSize.gigabyte, in: container) == nil)
        #expect(VisorVolumeSize.refusal(600 * ByteSize.gigabyte, in: container) == nil)
        #expect(VisorVolumeSize.refusal(601 * ByteSize.gigabyte, in: container)?.hasPrefix("At most 600 GB here") == true)
        #expect(VisorVolumeSize.refusal(32 * ByteSize.gigabyte, in: container) == "Visor's volume needs at least 64 GB.")
        // The fixture's own disk: 200 GB, 127 GB free, less 64 GB: not enough.
        let small = try Disks.fresh().containers[0]
        #expect(VisorVolumeSize.suggested(in: small) < VisorVolumeSize.minimumBytes)
        #expect(VisorVolumeSize.refusal(64 * ByteSize.gigabyte, in: small)?.contains("Free some space first") == true)
    }

    @Test func itsMadeAtAFixedSizeAsThePersonWithSpotlightOff() throws {
        let survey = try roomy()
        let commands = try survey.state(for: .visor).createVisorCommands(size: 256 * ByteSize.gigabyte)
        #expect(commands.map(\.argv) == [
            ["/usr/sbin/diskutil", "apfs", "addVolume", "disk3", "Case-sensitive APFS", "Visor", "-reserve", "256000000000b", "-quota", "256000000000b"],
            ["/usr/bin/mdutil", "-i", "off", "/Volumes/Visor"],
        ], "no chown or chmod: it's made as the person, and mounted as theirs")
        try VolumeGuard.check(commands, against: survey)
        #expect(throws: DiskVolumesError.self) { try survey.state(for: .visor).createVisorCommands(size: 900 * ByteSize.gigabyte) }
        for role in [VolumeRole.sessions, .sources, .admin] {
            #expect(throws: DiskVolumesError.self, "\(role) is a folder of it now") { try survey.state(for: role).createVisorCommands(size: 256 * ByteSize.gigabyte) }
        }
        #expect(throws: DiskVolumesError.self, "never made twice") { try Disks.both().state(for: .visor).createVisorCommands(size: 64 * ByteSize.gigabyte) }
    }

    @Test func onlyVisorsOwnVolumeIsRemovedAndOnlyWhenAsked() throws {
        let both = try Disks.both()
        let visor = both.state(for: .visor)
        let remove = try visor.removeCommands()
        #expect(remove.map(\.description) == ["diskutil apfs deleteVolume \(try #require(visor.volume?.uuid))"])
        #expect(throws: DiskVolumesError.self, "not asked") { try VolumeGuard.check(remove, against: both) }
        try VolumeGuard.check(remove, against: both, removingVisor: true)
        // Sessions, by any name, never; nor another volume, even when asked.
        let sessions = try #require(both.state(for: .sessions).volume)
        for target in [sessions.uuid, sessions.device, "Sessions"] {
            let attempt = DiskCommand(arguments: ["apfs", "deleteVolume", target])
            #expect(throws: DiskVolumesError.self, "\(target)") { try VolumeGuard.check([attempt], against: both, removingVisor: true) }
        }
        let byDevice = DiskCommand(arguments: ["apfs", "deleteVolume", try #require(visor.volume?.device)])
        #expect(throws: DiskVolumesError.self, "by its UUID alone") { try VolumeGuard.check([byDevice], against: both, removingVisor: true) }
        #expect(throws: DiskVolumesError.self) { try both.state(for: .sessions).removeCommands() }
        // Mounted elsewhere: not Visor's own as found, so not removed.
        var moved = both
        let index = try #require(moved.infos.firstIndex { $0.volumeName == "Visor" })
        moved.infos[index].mountPoint = "/Volumes/Visor 1"
        #expect(throws: DiskVolumesError.self) { try moved.state(for: .visor).removeCommands() }
        #expect(throws: DiskVolumesError.self) { try VolumeGuard.check(remove, against: moved, removingVisor: true) }
    }

    @Test func itsFoldersAreMadeAndLeftOutOfTimeMachine() throws {
        let volume = FileManager.default.temporaryDirectory.appendingPathComponent("visor-volume-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: volume) }
        try FileManager.default.createDirectory(at: volume.appendingPathComponent(".fseventsd"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: volume.appendingPathComponent("Mine"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: volume.appendingPathComponent("loose.txt"))
        var excluded: Set<String> = [volume.appendingPathComponent("Data").path]
        let problems = VolumeFolders.prepare(volume: volume, isExcluded: { excluded.contains($0.path) },
                                             exclude: { excluded.insert($0.path) })
        #expect(problems.isEmpty)
        #expect(VolumeFolders.names == ["Sessions", "Sources", "Admin", "Data", "Caches", "Logs", "tmp", "run", "Containers"])
        for name in VolumeFolders.names {
            #expect(FileManager.default.fileExists(atPath: volume.appendingPathComponent(name).path), "\(name) made")
        }
        #expect(excluded == Set((VolumeFolders.names + ["Mine"]).map { volume.appendingPathComponent($0).path }),
                "every folder at the top, a person's own too; not the system's dot folders, nor a file")
        #expect(VolumeFolders.included(volume: volume, isExcluded: { excluded.contains($0.path) }).isEmpty)
        excluded.remove(volume.appendingPathComponent("Logs").path)
        #expect(VolumeFolders.included(volume: volume, isExcluded: { excluded.contains($0.path) }) == ["Logs"])
        struct Refused: Error {}
        let failed = VolumeFolders.prepare(volume: volume, isExcluded: { _ in false }, exclude: { _ in throw Refused() })
        #expect(failed.count == VolumeFolders.names.count + 1)
    }
}

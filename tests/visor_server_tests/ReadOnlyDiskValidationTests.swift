// Read-only disks a person can add to the Sessions container: which places
// are refused, how a list is cleaned, why one can't be added, and the JSON
// round-trip of the record and its status.

import Foundation
import VisorProtocol
@testable import VisorServer
import Testing

@Suite struct ReadOnlyDiskValidationTests {
    private static let sha = String(repeating: "ab", count: 32)

    private func disk(_ path: String = "/Volumes/x/a.ext4", _ place: String = "/opt/data", sha: String = sha) -> ContainerReadOnlyDisk {
        ContainerReadOnlyDisk(path: path, place: place, sha256: sha, size: 1, inode: 1, changedAt: 1)
    }

    @Test func aWholePathAwayFromTheSystemAndSharesIsAllowed() {
        #expect(ContainerReadOnlyDisk.refusal(place: "/opt/data") == nil)
        #expect(ContainerReadOnlyDisk.refusal(place: "/srv2/thing") == nil)
    }

    @Test func theSystemAndSharedFoldersAreRefused() {
        for place in ["/", "/usr", "/usr/local", "/etc/x", "/root", "/var/lib", "/opt/visor", "/opt/visor/bin",
                      "/Volumes", "/Volumes/Sessions", "/dev", "/proc"] {
            #expect(ContainerReadOnlyDisk.refusal(place: place) != nil, "\(place) should be refused")
        }
    }

    @Test func aPlaceThatIsntWholeIsRefused() {
        for place in ["opt/data", "/opt/../etc", "/opt/./data", "/opt/data/", "", "/"] {
            #expect(ContainerReadOnlyDisk.refusal(place: place) != nil, "\(place) isn't a whole path")
        }
    }

    @Test func cleaningDropsBadPlacesChecksumsDuplicatesAndTheExtra() {
        let good = disk("/m/a.ext4", "/opt/a")
        let bad = disk("/m/b.ext4", "/etc")                       // a refused place
        let notHex = disk("/m/c.ext4", "/opt/c", sha: "nope")     // not a SHA-256
        let relative = disk("rel/d.ext4", "/opt/d")               // path not absolute
        let dup = disk("/m/e.ext4", "/opt/a")                     // the place of `good`
        let extra = (1...6).map { disk("/m/x\($0).ext4", "/opt/x\($0)") }
        let cleaned = ContainerSettings.cleaned(disks: [good, bad, notHex, relative, dup] + extra)
        #expect(cleaned.map(\.place).prefix(1) == ["/opt/a"])
        #expect(!cleaned.contains { $0.place == "/etc" || $0.place == "/opt/c" || $0.place == "/opt/d" })
        #expect(cleaned.filter { $0.place == "/opt/a" }.count == 1, "the duplicate place is dropped")
        #expect(cleaned.count == ContainerReadOnlyDisk.maximum, "at most the maximum")
    }

    @Test func addingSaysWhyWhenItCant() {
        let have = [disk("/m/a.ext4", "/opt/a")]
        #expect(ContainerSettings.refusal(adding: disk("/m/b.ext4", "/opt/b"), to: have) == nil)
        #expect(ContainerSettings.refusal(adding: disk("rel/b.ext4", "/opt/b"), to: have) != nil, "path not absolute")
        #expect(ContainerSettings.refusal(adding: disk("/m/b.ext4", "/etc"), to: have) != nil, "refused place")
        #expect(ContainerSettings.refusal(adding: disk("/m/b.ext4", "/opt/b", sha: "x"), to: have) != nil, "bad checksum")
        #expect(ContainerSettings.refusal(adding: disk("/m/b.ext4", "/opt/a"), to: have) != nil, "place taken")
        let full = (1...ContainerReadOnlyDisk.maximum).map { disk("/m/f\($0).ext4", "/opt/f\($0)") }
        #expect(ContainerSettings.refusal(adding: disk("/m/b.ext4", "/opt/b"), to: full) != nil, "list full")
    }

    @Test func settingsDropAnInvalidDiskAndKeepTheRest() throws {
        let json = #"""
        {"container":{"disks":[
          {"path":"/m/a.ext4","place":"/opt/a","sha256":"\#(Self.sha)","size":10,"inode":3,"changedAt":5},
          {"path":"/m/b.ext4","place":"/etc","sha256":"\#(Self.sha)","size":1,"inode":1,"changedAt":1}
        ]}}
        """#
        let settings = try JSONDecoder().decode(ServerSettings.self, from: Data(json.utf8))
        let disks = try #require(settings.container?.disks)
        #expect(disks.map(\.place) == ["/opt/a"])
        #expect(disks[0].size == 10 && disks[0].inode == 3 && disks[0].changedAt == 5)
    }

    @Test func theRecordAndItsStatusRoundTripThroughJSON() {
        let disk = disk("/m/a.ext4", "/opt/a")
        #expect(ContainerReadOnlyDisk(json: disk.json) == disk)
        let off = ContainerReadOnlyDiskStatus(place: "/opt/a", attached: false, off: "its file changed")
        let on = ContainerReadOnlyDiskStatus(place: "/opt/b", attached: true)
        #expect(ContainerReadOnlyDiskStatus(json: off.json) == off)
        #expect(ContainerReadOnlyDiskStatus(json: on.json) == on)
    }

    @Test func statusCarriesReadOnlyDisksOverJSON() {
        var status = ContainerStatus(state: .running)
        status.readOnlyDisks = [ContainerReadOnlyDiskStatus(place: "/opt/a", attached: true),
                                ContainerReadOnlyDiskStatus(place: "/opt/b", attached: false, off: "gone")]
        #expect(ContainerStatus(json: status.json)?.readOnlyDisks == status.readOnlyDisks)
        // Absent (an older server) reads as empty.
        #expect(ContainerStatus(json: ContainerStatus(state: .running).json)?.readOnlyDisks == [])
    }
}

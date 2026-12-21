// The containers' folders in either layout, and the guest's paths mapped to
// the host's folders and back.

import DiskVolumes
import Testing

@Suite struct LayoutTests {
    private func volumes(mounted: Set<String>) -> DiskVolumes {
        func located(_ role: VolumeRole) -> LocatedVolume {
            LocatedVolume(role: role, path: role.mountPoint, isMounted: mounted.contains(role.mountPoint), record: nil)
        }
        return DiskVolumes(sessions: located(.sessions), sources: located(.sources), visor: located(.visor), admin: located(.admin),
                           status: nil)
    }

    @Test func oneVolumeHasEachAreaAsAFolderAtItsUsualGuestPath() {
        let layout = VisorLayout.oneVolume(at: "/Volumes/Visor/")
        #expect(layout.kind == .oneVolume)
        #expect(layout.host(.sessions) == "/Volumes/Visor/Sessions")
        #expect(layout.host(.sources) == "/Volumes/Visor/Sources")
        #expect(layout.host(.admin) == "/Volumes/Visor/Admin")
        #expect(layout.guest(.sessions) == "/Volumes/Sessions")
        #expect(layout.guest(.sources) == "/Volumes/Sources")
        #expect(layout.guest(.admin) == "/Volumes/Admin")
    }

    @Test func aMountedSessionsVolumeKeepsTheSeparateLayout() {
        let layout = VisorLayout.locate(volumes(mounted: ["/Volumes/Sessions", "/Volumes/Sources", "/Volumes/Visor"]))
        #expect(layout.kind == .separateVolumes)
        for area in VisorArea.allCases {
            #expect(layout.host(area) == area.guestPath)
            #expect(layout.guest(area) == area.guestPath)
        }
        #expect(layout.host(forGuest: "/Volumes/Sessions/Claude/abc") == "/Volumes/Sessions/Claude/abc")
    }

    @Test func theVisorVolumeAloneIsOneVolume() {
        let layout = VisorLayout.locate(volumes(mounted: ["/Volumes/Visor"]))
        #expect(layout == VisorLayout.oneVolume(at: "/Volumes/Visor"))
    }

    @Test func nothingMountedIsTheSeparateLayoutWhereItWouldBe() {
        let layout = VisorLayout.locate(volumes(mounted: []))
        #expect(layout.kind == .separateVolumes)
        #expect(layout.host(.sessions) == "/Volumes/Sessions")
    }

    @Test func separateVolumesKeepVolumesJsonsPaths() {
        var found = volumes(mounted: ["/Volumes/Sessions"])
        found.sources.path = "/Volumes/Checkouts"
        let layout = VisorLayout.locate(found)
        #expect(layout.host(.sources) == "/Volumes/Checkouts")
        #expect(layout.guest(.sources) == "/Volumes/Checkouts")
    }

    @Test func guestPathsMapToTheHostsFoldersAndBack() {
        let layout = VisorLayout.oneVolume(at: "/Volumes/Visor")
        #expect(layout.host(forGuest: "/Volumes/Sessions") == "/Volumes/Visor/Sessions")
        #expect(layout.host(forGuest: "/Volumes/Sessions/") == "/Volumes/Visor/Sessions")
        #expect(layout.host(forGuest: "/Volumes/Sessions/Claude/abc/notes.md") == "/Volumes/Visor/Sessions/Claude/abc/notes.md")
        #expect(layout.host(forGuest: "/Volumes/Sources/visor") == "/Volumes/Visor/Sources/visor")
        #expect(layout.host(forGuest: "/Volumes/Admin/.claude") == "/Volumes/Visor/Admin/.claude")
        #expect(layout.guest(forHost: "/Volumes/Visor/Sessions/.claude/projects") == "/Volumes/Sessions/.claude/projects")
        #expect(layout.guest(forHost: "/Volumes/Visor/Admin") == "/Volumes/Admin")
        #expect(layout.area(ofGuest: "/Volumes/Sources/isomer") == .sources)
    }

    @Test func pathsOutsideTheAreasDontMap() {
        let layout = VisorLayout.oneVolume(at: "/Volumes/Visor")
        #expect(layout.host(forGuest: "/Volumes/SessionsOld/x") == nil)
        #expect(layout.host(forGuest: "/Users/someone/project") == nil)
        #expect(layout.guest(forHost: "/Volumes/Visor/Data/server.sqlite") == nil)
        #expect(layout.guest(forHost: "/Volumes/Visor") == nil)
        #expect(layout.area(ofGuest: "/Volumes/Visor/Sessions") == nil)
    }

    @Test func theLongestAreaWins() {
        // Settings may put the checkouts inside the sessions' folder.
        let layout = VisorLayout(kind: .oneVolume,
                                 hosts: [.sessions: "/Volumes/Visor/Sessions", .sources: "/Volumes/Visor/Sessions/src"],
                                 guests: [.sessions: "/Volumes/Sessions", .sources: "/Volumes/Sessions/src"])
        #expect(layout.area(ofGuest: "/Volumes/Sessions/src/visor") == .sources)
        #expect(layout.host(forGuest: "/Volumes/Sessions/src/visor") == "/Volumes/Visor/Sessions/src/visor")
        #expect(layout.area(ofGuest: "/Volumes/Sessions/Claude") == .sessions)
    }
}

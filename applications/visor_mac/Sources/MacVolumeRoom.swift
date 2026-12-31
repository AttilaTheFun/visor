// What Visor's volume has left (VolumeRoomWatch), looked at at the server's
// start and every hour: its owner told when it runs low, and Settings' row
// (VolumeRoomRow) while it is. And the copies of images no container starts
// from any more, removed a day after an update (OldTemplateSweep).

import DiskVolumes
import Foundation
import VisorContainerCore
import VisorServer

@MainActor
enum MacVolumeRoom {
    /// What was said, while it's low: over a restart, it isn't said again.
    static var file: URL { MacPlaces.data.appendingPathComponent("volume-room.json", isDirectory: false) }
    private static var watch: VolumeRoomWatch?
    private static var sweep: OldTemplateSweep?

    /// `engines`: the Sessions container's, then the admin one's, whose images' copies are in use. Nothing
    /// without the Visor volume.
    static func start(engines: [ContainerEngine], tellOwner: @escaping @Sendable (String) -> Void) {
        let volumes = DiskVolumes.locate(dataDirectory: MacPlaces.folders.data)
        guard watch == nil, volumes.visor.isMounted, let layout = try? ContainerLayout.locate(volumes) else { return }
        let volume = URL(fileURLWithPath: volumes.visor.path, isDirectory: true)
        let areas = VisorLayout.locate(volumes)
        // One on a volume of its own takes nothing of this one.
        let folders = VisorArea.allCases.map { (name: $0.folderName, url: URL(fileURLWithPath: areas.host($0), isDirectory: true)) }
            + ["Caches", "tmp"].map { (name: $0, url: volume.appendingPathComponent($0, isDirectory: true)) }
        let parts = VolumeParts(layout: layout, folders: folders, used: {
            let set = engines.map { $0.context.configuration() }.map { ($0.image, $0.diskGiB) }
            guard !set.contains(where: { $0.0 == nil }) else { return nil }
            return set.compactMap { image, gib in image.map { (image: $0, gib: gib) } }
        })
        let made = VolumeRoomWatch(volume: volume, file: file, measure: { parts.measured() }, tell: tellOwner, log: { ServerPlatform.current.log($0) })
        watch = made
        // The admin container's own folder is found by its name.
        let sweeping = OldTemplateSweep(layout: layout, containers: {
            zip([ContainerLayout.sessions, ContainerLayout.admin], engines).map { folder, engine in
                let set = engine.context.configuration()
                return OldTemplateSweep.Container(folder: folder, enabled: set.enabled, image: set.image, gib: set.diskGiB)
            }
        }, log: { ServerPlatform.current.log($0) })
        sweep = sweeping
        Task {
            await made.start()
            await sweeping.start()
        }
    }
}

// A session of this computer's (its agent here, natively or under
// agent-wrapper) whose folder is where a Mac with separate Visor volumes kept
// it (/Volumes/Sessions/…, /Volumes/Sources/…, /Volumes/Admin/…), on a Mac
// with one Visor volume, where those are the volume's folders
// (/Volumes/Visor/Sessions/…): its folder taken as the volume's, once, at
// the server's start, and kept. A Mac's data moved from separate volumes to
// one (docs/studio-migration.md) left them pointing at folders that are no
// longer there, and their agents couldn't start. A container's session keeps
// the guest's path, which the container maps (VisorLayout); a runner's
// folder is its runner's.

import Foundation
import VisorSystem

extension VisorServer {
    /// Each session of this computer's whose folder isn't here, but is at
    /// the Visor volume's place for it (`onVolume`), moved there: its folder
    /// and its move's, kept and said. What was moved, by id.
    @discardableResult
    public func takeFoldersOntoVolume(_ onVolume: (String) -> String?) -> [String] {
        var moved: [String] = []
        for record in sessions {
            // In a container, or on a runner: its folder is that place's.
            if isInContainer(record) || (record.driven && !isDialIn(record)) { continue }
            let old = record.info.cwd
            guard !HostFolders.exists(old), let new = onVolume(old), new != old, HostFolders.exists(new) else { continue }
            record.setCWD(new)
            if record.move?.cwd == old { record.move?.cwd = new }
            record.refreshResume()
            moved.append(record.info.id)
            Self.log("\(record.info.title) (\(record.info.id)): its folder \(old) is on the Visor volume now, at \(new)")
        }
        if !moved.isEmpty {
            saveArchiveNow()
            broadcastSessions()
        }
        return moved
    }
}

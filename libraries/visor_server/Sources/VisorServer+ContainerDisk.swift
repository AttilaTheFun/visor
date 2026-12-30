// A container's disk that may be damaged (docs/containers.md, "Its disk,
// whole"): each session in it is told, once, after the next words its agent
// is given. No turn is started for it.

import Foundation
import VisorProtocol

extension VisorServer {
    /// How `placed`'s disk stands now, kept for the turns to come; not asked
    /// while no session is there to be told.
    func lookAtContainerDisk(in placed: PlacedContainer) async {
        guard sessions.contains(where: { !$0.info.archived && container(of: $0) == placed }), let disk = await engine(for: placed)?.status().disk else { return }
        containerDisks[placed] = disk
        // A sound one, since: told again should that be damaged too.
        guard !disk.isSuspect else { return }
        for record in sessions where record.toldOfDisk == placed { record.toldOfDisk = nil }
    }

    /// `text` as `record`'s agent is to have it: with word of its
    /// container's disk after it, where that's owed. A command goes as it is.
    func withWordOfDisk(_ text: String, for record: SessionRecord) -> String {
        guard let placed = container(of: record), let disk = containerDisks[placed], let warning = disk.warning,
              record.toldOfDisk != placed, !SessionRecord.isCommand(text) else { return text }
        record.toldOfDisk = placed
        return text + SessionRecord.joinedSeparator + "[Visor: \(Self.wordOfDisk(warning))]"
    }

    static func wordOfDisk(_ warning: String) -> String {
        "About the container you run in: \(warning) What is on it (its system, installed packages, /root, /tmp, builds' output) may be wrong or "
            + "fail to be read; the folders shared from the Mac, your session's among them, aren't on it. Keep what matters in those, "
            + "and don't repair the disk: a person replaces it, in Visor's Settings."
    }
}

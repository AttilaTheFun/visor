// sessions/rootfs.json: the image the Sessions container's root filesystem
// was cloned from. It's kept across starts (what agents installed in it
// stays) while the image and its size are the same. A release's new image
// after a release's, or a new size, gives it a new, empty clone in its
// place at its next start; where either image is one a person chose
// (Settings'), or a box was ever made on the old disk, that one is set aside
// whole instead (KeptDisk).

import Foundation

struct RootfsRecord: Codable, Equatable, Sendable {
    /// The image's digest (`sha256:…`).
    var image: String
    /// The template it was cloned from.
    var template: String
    /// Whether a person chose the image, rather than a release; nil from
    /// before it was recorded: a release's.
    var chosen: Bool?
    /// Whether a box was ever made on it: it's set aside then, not deleted,
    /// when another takes its place.
    var hadBoxes: Bool?
    /// The sessions deleted while it didn't run, whose boxes' files go at its
    /// next start.
    var boxesToDelete: [String]?
    /// Set on the record of a disk set aside to recover from (damaged, or a
    /// New Disk): it's never brought back by itself, only recovered from and
    /// deleted by hand (KeptDisk, `recovery`).
    var suspect: Bool?
    /// A fresh id each time a disk is made or brought into place, so a New
    /// Disk marker names the exact disk it was asked for: once that disk is
    /// replaced, the fresh one has another id and the marker no longer
    /// applies, even if it was left behind. Nil from before it was recorded.
    var id: String?
    /// What was last said to the owner of this disk (ContainerEngine+
    /// DiskNotice), so that a restart doesn't say it again; nil: nothing.
    var troubleSaid: String?

    /// Its size; the default where the template's name has none.
    var gib: Int { ContainerLayout.gib(ofTemplate: template) }

    static func read(_ url: URL) -> RootfsRecord? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(RootfsRecord.self, from: $0) }
    }

    func write(_ url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

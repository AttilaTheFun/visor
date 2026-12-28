// sessions/rootfs.json: the image the Sessions container's root filesystem
// was cloned from. It's kept across starts (what agents installed in it
// stays) while the image and its size are the same; a new image (a
// release's, or Settings') or a new size gives it a new, empty clone at its next start, which is only ever
// once it's idle.

import Foundation

struct RootfsRecord: Codable, Equatable, Sendable {
    /// The image's digest (`sha256:…`).
    var image: String
    /// The template it was cloned from.
    var template: String

    /// Its size; the default where the template's name has none.
    var gib: Int { ContainerLayout.gib(ofTemplate: template) }

    static func read(_ url: URL) -> RootfsRecord? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(RootfsRecord.self, from: $0) }
    }

    func write(_ url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

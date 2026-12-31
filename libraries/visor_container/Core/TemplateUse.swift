// templates/in-use.json: which images' copies the containers start from,
// since when, and which they started from before, kept for going back.

import Foundation

struct TemplateUse: Codable, Equatable, Sendable {
    /// The copies' names in `templates/journaled/`.
    var names: Set<String>
    var before: Set<String>
    var since: Date

    static func read(_ url: URL) -> TemplateUse? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(TemplateUse.self, from: $0) }
    }

    func write(_ url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

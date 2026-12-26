// An app of this computer's that an admin session may look at and reopen
// (mac_app; docs/containers.md, "The computer's apps"): named by the owner
// in the data folder's `admin-apps.json`, a list of these. Without that
// file there are none, and no agent has the tool. Visor names no app itself.

import Foundation
import VisorProtocol

package struct AdminApp: Codable, Equatable, Sendable {
    /// What an agent calls it: lowercase letters, digits and `-`.
    package var name: String
    /// Its bundle identifier.
    package var bundle: String
    /// Its background agent's launchd label, if it has one.
    package var agent: String?
    /// Where its releases are published on GitHub, `owner/name`.
    package var repository: String?
    /// An address of its own on this computer that answers 200 while it is
    /// well: http on loopback alone.
    package var health: String?

    package struct Problem: Error, Equatable, CustomStringConvertible {
        package let description: String
    }

    package static func file(in folder: URL) -> URL { folder.appendingPathComponent("admin-apps.json", isDirectory: false) }

    /// Those named in `file`; none where there's no such file.
    package static func load(_ file: URL) throws(Problem) -> [AdminApp] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let apps: [AdminApp]
        do {
            apps = try JSONDecoder().decode([AdminApp].self, from: Data(contentsOf: file))
        } catch {
            throw Problem(description: "admin-apps.json can't be read: \(error)")
        }
        for app in apps { try app.check() }
        guard Set(apps.map(\.name)).count == apps.count else { throw Problem(description: "admin-apps.json names an app twice") }
        return apps
    }

    private func check() throws(Problem) {
        func plain(_ text: String, _ others: String) -> Bool {
            !text.isEmpty && text.utf8.count <= 128 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || others.contains($0)) }
        }
        guard plain(name, "-"), name == name.lowercased() else {
            throw Problem(description: "admin-apps.json: a name is lowercase letters, digits and -")
        }
        guard plain(bundle, ".-") else { throw Problem(description: "admin-apps.json: \(name)'s bundle isn't a bundle identifier") }
        if let agent, !plain(agent, ".-_") { throw Problem(description: "admin-apps.json: \(name)'s agent isn't a launchd label") }
        if let repository {
            let parts = repository.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, parts.allSatisfy({ plain($0, ".-_") && $0 != "." && $0 != ".." }) else {
                throw Problem(description: "admin-apps.json: \(name)'s repository isn't owner/name")
            }
        }
        if let health {
            guard let url = URLComponents(string: health), url.scheme == "http", url.user == nil, url.password == nil,
                  ["127.0.0.1", "localhost"].contains(url.host ?? "") else {
                throw Problem(description: "admin-apps.json: \(name)'s health isn't an http address on 127.0.0.1")
            }
        }
    }
}

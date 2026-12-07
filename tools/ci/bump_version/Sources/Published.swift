// Whether a version is published: its tag on origin (`git ls-remote --tags
// origin refs/tags/v<version>`). Only a published release has a `v*` tag
// (a draft has none until it's published), so a tag there means the
// committed version has gone out and the line must move on.

import Foundation

enum Published {
    /// Whether `tag` is on origin; nil when origin couldn't be asked
    /// (no network, no remote): then nobody can say.
    static func tag(_ tag: String, in root: URL) -> Bool? {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        git.arguments = ["git", "-C", root.path, "ls-remote", "--tags", "origin", "refs/tags/\(tag)"]
        let out = Pipe()
        git.standardOutput = out
        git.standardError = FileHandle.nullDevice
        do { try git.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        git.waitUntilExit()
        guard git.terminationStatus == 0 else { return nil }
        return !String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

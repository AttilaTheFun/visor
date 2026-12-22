// The agent's own program (claude, codex) a session's agent was started
// with, and as it's installed now: restart_agent restarts an agent whose
// program has been replaced since it started (an upgrade in place), as well
// as one under an older agent-wrapper (VisorServer+WrapperUpdate).
//
// On this computer it's the file the tool resolves to, through its links:
// its size, modification time and inode, and its version where that's cheap
// to read (an npm install's package.json, or a versioned file's name, as
// Claude Code's own installer leaves it). In the Sessions container, which
// the server sees no files of, it's the version the program itself says
// (`claude --version`), asked in the container.

import Foundation

package struct AgentBinary: Codable, Equatable, Sendable {
    /// The file, its links resolved; nil where it isn't seen (a container's).
    package var path: String?
    package var size: Int64?
    /// Its modification time, in seconds since 1970.
    package var modified: Double?
    package var inode: UInt64?
    /// Its version (MAJOR.MINOR.PATCH), where known.
    package var version: String?

    package init(path: String? = nil, size: Int64? = nil, modified: Double? = nil, inode: UInt64? = nil, version: String? = nil) {
        self.path = path
        self.size = size
        self.modified = modified
        self.inode = inode
        self.version = version
    }

    /// The program at `executable` (a tool found on the PATH), its links
    /// resolved: nil when there's no such file.
    package static func read(_ executable: String) -> AgentBinary? {
        let resolved = URL(fileURLWithPath: executable).resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path) else { return nil }
        return AgentBinary(path: resolved.path, size: (attributes[.size] as? NSNumber)?.int64Value,
                           modified: (attributes[.modificationDate] as? Date)?.timeIntervalSince1970,
                           inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value, version: version(of: resolved))
    }

    /// The version of the program at `file`: its npm package's (the
    /// nearest package.json, up to three folders above it, of a package
    /// named for Claude Code or Codex), else its own name's when that is a
    /// version (Claude Code's installer's `versions/2.1.356`).
    static func version(of file: URL) -> String? {
        var folder = file.deletingLastPathComponent()
        for _ in 0..<4 {
            let manifest = folder.appendingPathComponent("package.json")
            if let data = try? Data(contentsOf: manifest),
               let package = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let name = package["name"] as? String, name.contains("claude-code") || name.contains("codex"),
               let version = package["version"] as? String, isVersion(version) {
                return version
            }
            folder = folder.deletingLastPathComponent()
        }
        let name = file.lastPathComponent
        return isVersion(name) ? name : nil
    }

    /// The version in what `claude --version` or `codex --version` printed
    /// ("2.1.356 (Claude Code)", "codex-cli 0.98.0"): its first word that is
    /// one.
    package static func version(printed: String) -> String? {
        printed.split(whereSeparator: \.isWhitespace).map(String.init).first(where: isVersion)
    }

    /// Whether `word` is MAJOR.MINOR.PATCH (with anything after a `-`).
    static func isVersion(_ word: String) -> Bool {
        let core = word.split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    /// Whether the program installed now is another than this one, which
    /// an agent started with: another version where both say one, else
    /// another file (its path, size, time or inode) where both are seen.
    /// Not known to differ otherwise.
    package func replaced(by now: AgentBinary) -> Bool {
        if let version, let current = now.version { return version != current }
        guard path != nil, now.path != nil else { return false }
        return path != now.path || size != now.size || modified != now.modified || inode != now.inode
    }
}

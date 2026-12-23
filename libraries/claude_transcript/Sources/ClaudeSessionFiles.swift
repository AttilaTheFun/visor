// Where Claude Code keeps a session: <its config folder>/projects/<the
// folder's path with "/", "." and "_" as "-">/<session id>.jsonl — the
// config folder ~/.claude, or $CLAUDE_CONFIG_DIR when it is set. The folder is fixed
// when the session starts and kept through renames, so a session whose
// folder moved is looked for everywhere before it is given up on.

import Foundation
import Synchronization

public enum ClaudeSessionFiles {
    /// Whose home the sessions are under: the user's, unless a test says.
    public static var home: URL {
        get { homeDirectory.withLock { $0 } }
        set { homeDirectory.withLock { $0 = newValue } }
    }
    private static let homeDirectory = Mutex(FileManager.default.homeDirectoryForCurrentUser)

    public static func projectsRoot(home: URL = ClaudeSessionFiles.home) -> URL {
        configDirectory(home: home).appendingPathComponent("projects")
    }

    /// Claude Code's own folder: $CLAUDE_CONFIG_DIR when it is set (as
    /// Claude Code reads it, and the agents this server starts inherit
    /// it), else ~/.claude under `home`.
    public static func configDirectory(home: URL = ClaudeSessionFiles.home,
                                       environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let set = environment["CLAUDE_CONFIG_DIR"], !set.isEmpty {
            return URL(fileURLWithPath: (set as NSString).expandingTildeInPath, isDirectory: true)
        }
        return home.appendingPathComponent(".claude", isDirectory: true)
    }

    /// The project directory's name for a folder.
    /// `followingLinks` false: the path as given, for a Claude Code that
    /// sees it where none of its links are (a container's mount of it).
    public static func projectDirectoryName(for cwd: String, followingLinks: Bool = true) -> String {
        // The folder as Claude Code sees it: the real path, then every
        // UTF-16 unit that isn't an ASCII letter or digit as "-", as its
        // `[^a-zA-Z0-9]` does. Not only "/", "." and "_": a space ("~/Library/
        // Application Support/…") kept as one named a folder Claude never
        // looks in, and a conversation moved there didn't resume.
        let path = (cwd as NSString).expandingTildeInPath
        let name = followingLinks ? realPath(path) : path
        return String(decoding: name.utf16.map { unit -> UInt16 in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: unit
            default: 0x2D
            }
        }, as: UTF16.self)
    }

    /// An absolute path with every symbolic link in it followed, as
    /// realpath(3) gives it — not Foundation's resolvingSymlinksInPath,
    /// which strips "/private" on a Mac and so names /tmp's directory
    /// "-tmp" where Claude Code has "-private-tmp". Any other path is
    /// given back as it is. The server's folder move (FolderMove) names a
    /// session's new project by it, as Claude Code will, and pi names its
    /// own session folders the same way.
    public static func realPath(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        var resolved = ""
        var pending = path.split(separator: "/").map(String.init)
        var links = 0
        while !pending.isEmpty {
            let part = pending.removeFirst()
            if part == "." { continue }
            if part == ".." {
                resolved = (resolved as NSString).deletingLastPathComponent
                if resolved == "/" { resolved = "" }
                continue
            }
            let candidate = resolved + "/" + part
            // A loop of links goes no further than realpath would.
            if links < 40, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate) {
                links += 1
                if target.hasPrefix("/") { resolved = "" }
                pending = target.split(separator: "/").map(String.init) + pending
            } else {
                resolved = candidate
            }
        }
        return resolved.isEmpty ? "/" : resolved
    }

    /// Where a session's file should be, whether or not it exists yet.
    public static func expectedURL(sessionID: String, cwd: String, home: URL = ClaudeSessionFiles.home) -> URL {
        projectsRoot(home: home).appendingPathComponent(projectDirectoryName(for: cwd)).appendingPathComponent(sessionID + ".jsonl")
    }

    /// A session's file: under its folder's directory, or wherever it is.
    public static func locate(sessionID: String, cwd: String, home: URL = ClaudeSessionFiles.home) -> URL? {
        locate(sessionID: sessionID, cwd: cwd, projects: projectsRoot(home: home))
    }

    /// A session's file under another Claude folder's `projects` (the
    /// Sessions container's, CLAUDE_CONFIG_DIR there): under its folder's
    /// directory, or wherever it is.
    public static func locate(sessionID: String, cwd: String, projects root: URL) -> URL? {
        let expected = root.appendingPathComponent(projectDirectoryName(for: cwd)).appendingPathComponent(sessionID + ".jsonl")
        if FileManager.default.fileExists(atPath: expected.path) { return expected }
        for directory in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let candidate = directory.appendingPathComponent(sessionID + ".jsonl")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}

import Foundation

/// Where Claude Code keeps a working directory's conversations, worked out
/// here on its own and never taken from Visor's code, so that a test of
/// Visor catches Visor naming the folder otherwise (visor#592): its config
/// folder ($CLAUDE_CONFIG_DIR, else ~/.claude), then `projects/`, then the
/// directory's real path with every UTF-16 unit that isn't an ASCII letter
/// or digit as "-" (Claude Code's `[^a-zA-Z0-9]`). Claude Code shortens a
/// name over 200 characters with a hash; this doesn't, as no test's path
/// is that long.
enum ClaudeProjectFolder {
    static func configFolder(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let set = environment["CLAUDE_CONFIG_DIR"], !set.isEmpty { return URL(fileURLWithPath: set, isDirectory: true) }
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".claude", isDirectory: true)
    }

    /// The folder's name for `cwd`.
    static func name(for cwd: String) -> String {
        String(decoding: realPath(cwd).utf16.map { unit -> UInt16 in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: unit
            default: 0x2D
            }
        }, as: UTF16.self)
    }

    /// The conversation `session` of a session working in `cwd`.
    static func conversation(_ session: String, cwd: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        configFolder(environment: environment).appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(name(for: cwd), isDirectory: true).appendingPathComponent(session + ".jsonl")
    }

    /// The path with every link followed, as realpath(3) gives it (a Mac's
    /// /tmp is /private/tmp), or as it is when it can't be.
    static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

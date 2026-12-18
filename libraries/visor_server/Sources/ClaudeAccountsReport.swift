// How agent-proxy's Claude accounts stand (docs/containers.md, "Claude's
// credential"): which one it uses now, and each it has marked, at its limit
// until a time or failing (Anthropic refused it as a credential), written by
// agent-proxy each time that changes to `agent-proxy/claude-accounts.json`
// in the server's data folder, and read by the server for `GET
// /api/container`. Names alone, never a token. agent-proxy runs in another
// process on a Mac, so this is how the server hears of it.

import Foundation

/// The accounts' state, as agent-proxy last wrote it.
public struct ClaudeAccountsReport: Codable, Equatable, Sendable {
    /// What one is marked as.
    public enum State: String, Codable, Sendable {
        /// Anthropic's usage or rate limit for the subscription refused it.
        case limited
        /// Anthropic refused it as a credential (401).
        case failing
    }

    /// One account's mark: passed over until `until` (seconds since 1970).
    public struct Mark: Codable, Equatable, Sendable {
        public var state: State
        public var until: Double

        public init(state: State, until: Double) {
            self.state = state
            self.until = until
        }
    }

    /// The one agent-proxy used last; nil before its first request.
    public var using: String?
    /// The marked ones, by name.
    public var marks: [String: Mark]

    public init(using: String? = nil, marks: [String: Mark] = [:]) {
        self.using = using
        self.marks = marks
    }

    /// `<data folder>/agent-proxy/claude-accounts.json`.
    public static func file(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent("agent-proxy/claude-accounts.json")
    }

    /// As written at `file`; none there (or unreadable): nothing marked.
    public static func read(at file: URL) -> ClaudeAccountsReport {
        guard let data = try? Data(contentsOf: file), let read = try? JSONDecoder().decode(ClaudeAccountsReport.self, from: data) else {
            return ClaudeAccountsReport()
        }
        return read
    }

    /// Written at `file`, whole (mode 644: nothing secret is in it).
    public func write(to file: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// `name`'s mark while it holds at `now`; nil once it has passed.
    public func mark(_ name: String, now: Date = Date()) -> Mark? {
        guard let mark = marks[name], mark.until > now.timeIntervalSince1970 else { return nil }
        return mark
    }
}

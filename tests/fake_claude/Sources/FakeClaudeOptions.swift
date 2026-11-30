import Foundation

/// What fake-claude was asked, as Visor's ClaudeProcess and agent-wrapper's
/// HarnessLaunch ask `claude`: `-p --input-format stream-json
/// --output-format stream-json --verbose [--include-partial-messages]
/// [--model m] [--effort e] [--resume id [--fork-session]] [--permission-mode
/// mode] …`. The effort changes nothing but its log (a test's to check). The
/// other options they pass (`--mcp-config`, `--permission-prompt-tool`,
/// `--resume-session-at`) are taken and change nothing here;
/// an option it doesn't know is taken alone, without a value.
struct FakeClaudeOptions: Equatable {
    /// `--include-partial-messages`: the recording's `stream_event` lines
    /// are said; without it they are left out, as Claude Code leaves them.
    var partialMessages = false
    var resume: String?
    var forkSession = false
    var model: String?
    /// `--effort`: said in the log's first line (main.swift), for a test.
    var effort: String?
    var permissionMode: String?
    var inputFormat: String?
    var outputFormat: String?

    enum Problem: Error, CustomStringConvertible {
        case missingValue(String)
        case notStreamJSON

        var description: String {
            switch self {
            case .missingValue(let flag): "\(flag) needs a value"
            case .notStreamJSON: "fake-claude speaks only --input-format stream-json --output-format stream-json"
            }
        }
    }

    /// The options that take a value, as Claude Code's do.
    static let valued: Set<String> = [
        "--input-format", "--output-format", "--model", "--resume", "--permission-mode", "--mcp-config",
        "--permission-prompt-tool", "--effort", "--resume-session-at", "--append-system-prompt", "--settings",
        "--fallback-model", "--max-turns", "--session-id", "--allowedTools", "--disallowedTools",
    ]

    init(arguments: [String]) throws(Problem) {
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            var value: String?
            if Self.valued.contains(flag) {
                guard let next = rest.popFirst() else { throw .missingValue(flag) }
                value = next
            }
            switch flag {
            case "--include-partial-messages": partialMessages = true
            case "--fork-session": forkSession = true
            case "--resume": resume = value
            case "--model": model = value
            case "--effort": effort = value
            case "--permission-mode": permissionMode = value
            case "--input-format": inputFormat = value
            case "--output-format": outputFormat = value
            default: break
            }
        }
        guard inputFormat == "stream-json", outputFormat == "stream-json" else { throw .notStreamJSON }
    }
}

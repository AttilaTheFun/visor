import Foundation

/// A recorded Claude Code run (README.md): JSON lines, each one of
///
/// - `{"in": {…}}`: a line claude read on stdin. A `user` one begins a
///   turn: the lines after it, to the next, are that turn's. Others (a
///   control request) are kept as they came and begin nothing;
/// - `{"ms": 40, "out": {…}}`: a line claude wrote on stdout, `ms`
///   milliseconds after the line before it (0 when not given);
/// - `{"until": "interrupt"}`: nothing more is said until claude is
///   interrupted: a turn stopped where it stands, or one that never ends;
/// - anything else (`{"comment": …}`): a note, skipped.
///
/// Lines out before the first turn are said as it starts. A conversation's
/// Nth prompt is answered with the Nth turn (the last again once they run
/// out), counting the prompts its file already has, so a resumed session
/// carries on where it was.
struct Recording {
    struct Line {
        var delay: Double
        var out: [String: Any]
        /// A file Claude Code writes beside the conversation's own (a
        /// subagent's `subagents/agent-<id>.meta.json` and `.jsonl`): its
        /// path from the conversation's folder (its file without
        /// `.jsonl`), and the JSON objects appended to it, a line each.
        var file: (path: String, lines: [Any])?

        /// Nothing is said until an interrupt comes (`{"until": "interrupt"}`).
        var untilInterrupted = false

        /// A `stream_event`, which only `--include-partial-messages` says.
        var partial: Bool { out["type"] as? String == "stream_event" }
    }

    var opening: [Line] = []
    var turns: [[Line]] = []

    enum Problem: Error, CustomStringConvertible {
        case unreadable(String)
        case badLine(Int)
        case noTurns(String)

        var description: String {
            switch self {
            case .unreadable(let path): "the recording \(path) can't be read"
            case .badLine(let number): "the recording's line \(number) isn't a JSON object"
            case .noTurns(let path): "the recording \(path) has no turn (no {\"in\": {\"type\": \"user\", …}} line)"
            }
        }
    }

    init(path: String) throws(Problem) {
        guard let data = FileManager.default.contents(atPath: path) else { throw .unreadable(path) }
        try self.init(text: String(decoding: data, as: UTF8.self))
        guard !turns.isEmpty else { throw .noTurns(path) }
    }

    init(text: String) throws(Problem) {
        var current: [Line]?
        for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { throw .badLine(index + 1) }
            if let input = object["in"] as? [String: Any] {
                guard input["type"] as? String == "user" else { continue }
                if let current { turns.append(current) }
                current = []
            } else if let out = object["out"] as? [String: Any] {
                let said = Line(delay: (object["ms"] as? Double ?? 0) / 1000, out: out)
                if current != nil { current?.append(said) } else { opening.append(said) }
            } else if object["until"] as? String == "interrupt" {
                current?.append(Line(delay: 0, out: [:], untilInterrupted: true))
            } else if let file = object["file"] as? [String: Any], let path = file["path"] as? String {
                let lines = file["lines"] as? [Any] ?? []
                let written = Line(delay: (object["ms"] as? Double ?? 0) / 1000, out: [:], file: (path, lines))
                if current != nil { current?.append(written) } else { opening.append(written) }
            }
        }
        if let current { turns.append(current) }
    }

    /// The turn that answers a conversation's `prompt`th prompt (from 1).
    func turn(answering prompt: Int) -> [Line] {
        turns[min(max(prompt, 1), turns.count) - 1]
    }
}

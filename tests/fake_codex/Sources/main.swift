// Copied from agent_protocol's Tests/FakeCodex (5d4b7ff, Apache-2.0, the same
// authors), for Visor's end-to-end test: a native Codex session under the
// real agent-wrapper (//tests/visor_e2e_tests).
//
// fake-codex: a stand-in for `codex app-server` in the wrapper's tests,
// JSON-RPC a line on stdio, played from a recording, as Visor's fake-claude
// plays Claude Code's. After codex's own arguments (app-server, -c …) it
// takes the recording's path and a log's: every line it is sent is kept in
// the log, for a test to read.
//
// The recording is a JSON object:
// - `thread`: the result `thread/start` and `thread/resume` answer with
//   (its `thread.id` is the thread's, unless resumed);
// - `turns`: for each `turn/start` in order (the last again after them),
//   the lines it plays, `$THREAD` and `$TURN` replaced. A line that is a
//   request of the server's (an `id` and a `method`) waits for the
//   wrapper's answer before the next. `{"hang": true}` leaves the turn
//   under way until it is interrupted: `turn/interrupt` ends it,
//   `turn/completed` with status "interrupted".
//
// - `refusals`, optional: how many times `thread/resume` is refused first,
//   as a thread another process still writes; below 0, always, as one gone.
//
// `turn/start` is answered at once with its turn (`turn-<n>`);
// `thread/compact/start` with `{}`, then `thread/compacted`; anything else
// with `{}`.
//
// Visor's own addition: `login --device-auth` prints a page and a one-time
// code as Codex does, coloured, and is signed in half a second later, as
// if the code had been entered; a line of the log says so.

import Foundation

struct FakeCodex {
    let recording: [String: Any]
    let log: FileHandle
    var thread: String
    var started = 0
    var refused = 0
    var hanging: String?

    init(recording path: String, log logPath: String) throws {
        recording = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any] ?? [:]
        if !FileManager.default.fileExists(atPath: logPath) { _ = FileManager.default.createFile(atPath: logPath, contents: nil) }
        log = try FileHandle(forWritingTo: URL(fileURLWithPath: logPath))
        log.seekToEndOfFile()
        thread = ((recording["thread"] as? [String: Any])?["thread"] as? [String: Any])?["id"] as? String ?? "fake-thread"
    }

    var turns: [[Any]] { recording["turns"] as? [[Any]] ?? [] }

    /// The next message sent, logged; nil at the end of input.
    func next() -> [String: Any]? {
        while let line = readLine(strippingNewline: true) {
            log.write(Data((line + "\n").utf8))
            if let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] { return message }
        }
        return nil
    }

    func say(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    func say(_ object: [String: Any]) {
        say(Self.encode(object))
    }

    func answer(_ id: Any, _ result: [String: Any]) {
        say(["id": id, "result": result])
    }

    static func encode(_ value: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes, .sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// An id as JSON, to compare ids of either kind.
    static func key(_ id: Any?) -> String? {
        guard let id, !(id is NSNull) else { return nil }
        return encode([id])
    }

    mutating func play(turn: String, lines: [Any]) {
        for case let line as [String: Any] in lines {
            if line["hang"] as? Bool == true {
                hanging = turn
                return
            }
            say(Self.encode(line).replacingOccurrences(of: "$THREAD", with: thread).replacingOccurrences(of: "$TURN", with: turn))
            if let id = Self.key(line["id"]), line["method"] != nil {
                // A request of the server's: the wrapper's answer first.
                while let message = next() {
                    if message["method"] == nil, Self.key(message["id"]) == id { break }
                    handle(message)
                }
            }
        }
    }

    mutating func handle(_ message: [String: Any]) {
        guard let method = message["method"] as? String, let id = message["id"], !(id is NSNull) else { return }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            answer(id, ["userAgent": "fake-codex/0.169.0", "platformFamily": "unix", "platformOs": "linux"])
        case "thread/resume" where refused < recording["refusals"] as? Int ?? 0:
            refused += 1
            say(["id": id, "error": ["code": -32603, "message": "thread \(params["threadId"] as? String ?? "") already has an active writer"]])
        case "thread/resume" where recording["refusals"] as? Int ?? 0 < 0:
            say(["id": id, "error": ["code": -32603, "message": "no rollout found"]])
        case "thread/start", "thread/resume":
            if method == "thread/resume", let resumed = params["threadId"] as? String { thread = resumed }
            var result = recording["thread"] as? [String: Any] ?? [:]
            var named = result["thread"] as? [String: Any] ?? [:]
            named["id"] = thread
            result["thread"] = named
            answer(id, result)
        case "turn/start":
            started += 1
            let turn = "turn-\(started)"
            answer(id, ["turn": ["id": turn, "items": [Any](), "status": "inProgress", "error": NSNull()]])
            let turns = self.turns
            if !turns.isEmpty { play(turn: turn, lines: turns[min(started, turns.count) - 1]) }
        case "turn/interrupt":
            answer(id, [:])
            if let turn = hanging {
                hanging = nil
                say(["method": "turn/completed", "params": ["threadId": thread, "turn": [
                    "id": turn, "items": [Any](), "status": "interrupted", "error": NSNull()]]])
            }
        case "thread/compact/start":
            answer(id, [:])
            say(["method": "thread/compacted", "params": ["threadId": thread, "turnId": "compact"]])
        default:
            answer(id, [:])
        }
    }

    mutating func run() {
        while let message = next() { handle(message) }
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write(Data("fake-codex: … <recording> <log>\n".utf8))
    exit(2)
}
if arguments.dropFirst().first == "login" {
    FileHandle.standardOutput.write(Data(("Follow these steps to sign in with ChatGPT using device code authorization:\n"
        + "\u{1B}[94mhttps://auth.openai.com/codex/device\u{1B}[0m\n\nEnter this one-time code\n   \u{1B}[94mFAKE-C0DE1\u{1B}[0m\n").utf8))
    Thread.sleep(forTimeInterval: 0.5)
    let log = arguments[arguments.count - 1]
    let kept = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
    try? (kept + arguments.dropFirst().dropLast(2).joined(separator: " ") + "\n").write(toFile: log, atomically: true, encoding: .utf8)
    print("Successfully logged in")
    exit(0)
}
do {
    var fake = try FakeCodex(recording: arguments[arguments.count - 2], log: arguments[arguments.count - 1])
    fake.run()
} catch {
    FileHandle.standardError.write(Data("fake-codex: \(error)\n".utf8))
    exit(1)
}

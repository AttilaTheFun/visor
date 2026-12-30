import Foundation

/// Claude Code played from a recording: each prompt read on stdin is kept
/// in the conversation's file and answered with its turn's lines, each
/// after its delay, its `stream_event`s only when partial messages were
/// asked for. A control request is answered at once between turns (an
/// interrupt has no turn to end: a turn is said whole, but for one
/// recorded to wait for it); a `set_model` is
/// taken as Claude Code takes it, each init after it saying that model,
/// and each message the recorded one wrote
/// (as `--model` does from the start), and `--permission-mode`'s mode
/// its permissionMode. Ends at the end of stdin, as
/// `claude -p` does.
struct Replay {
    let options: FakeClaudeOptions
    let recording: Recording
    let conversation: Conversation
    let log: (String) -> Void
    /// How the recorded delays are taken: 1 as recorded, 0 for none
    /// (FAKE_CLAUDE_PACE, for fake-claude's own tests).
    var pace = 1.0
    private let inbox = Inbox()

    func run() throws(Conversation.Problem) {
        var model = options.model
        try say(recording.opening, prompt: "", model: model, turn: false)
        while let line = inbox.next() {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            switch object["type"] as? String {
            case "user":
                guard let message = object["message"] as? [String: Any] else { continue }
                try conversation.addPrompt(message)
                log("turn \(conversation.prompts) of \(conversation.sessionID) in \(conversation.cwd)")
                try say(recording.turn(answering: conversation.prompts), prompt: Self.words(of: message), model: model)
            case "control_request":
                let id = object["request_id"] as? String ?? ""
                let subtype = (object["request"] as? [String: Any])?["subtype"] as? String ?? ""
                if subtype == "set_model", let next = (object["request"] as? [String: Any])?["model"] as? String, !next.isEmpty {
                    if next.hasPrefix("refused") {
                        log("model \(next) refused")
                        write(["type": "control_response", "response": ["subtype": "error", "request_id": id, "error": "no access to \(next)"]])
                        continue
                    }
                    model = next
                    log("model set to \(next)")
                    write(["type": "control_response", "response": ["subtype": "success", "request_id": id, "response": [:] as [String: Any]]])
                } else if subtype == "side_question" {
                    // Answered as Claude Code answers one: its words in
                    // `response.response`, with how many were asked before.
                    let asked = object["request"] as? [String: Any] ?? [:]
                    let question = asked["question"] as? String ?? ""
                    let before = (asked["history"] as? [Any])?.count ?? 0
                    log("side question: \(question)")
                    write(["type": "control_response", "response": ["subtype": "success", "request_id": id,
                                                                    "response": ["response": "On the side: \(question) (after \(before))"]]])
                } else {
                    // An interrupt, said in the log: a test checks none came.
                    if subtype == "interrupt" { log("interrupt asked") }
                    write(["type": "control_response", "response": ["subtype": "success", "request_id": id, "response": [:] as [String: Any]]])
                }
            default:
                continue
            }
        }
    }

    /// The turn's lines, each after its delay, kept in the file before it
    /// is said (Claude Code writes its file as it goes).
    /// The turn's last assistant message ends it (`end_turn` in the file);
    /// the opening's (`turn` false) ends none.
    private func say(_ lines: [Recording.Line], prompt: String, model: String?, turn: Bool = true) throws(Conversation.Problem) {
        let last = turn ? lines.lastIndex(where: { $0.file == nil && !$0.untilInterrupted && $0.out["type"] as? String == "assistant" }) : nil
        var recorded: String?
        for (index, line) in lines.enumerated() where options.partialMessages || !line.partial {
            if line.delay * pace > 0 { Thread.sleep(forTimeInterval: line.delay * pace) }
            if line.untilInterrupted {
                untilInterrupted()
                continue
            }
            if let file = line.file {
                write(file, prompt: prompt)
                continue
            }
            guard var out = filled(line.out, prompt: prompt) as? [String: Any] else { continue }
            if out["type"] as? String == "system", out["subtype"] as? String == "init" {
                recorded = out["model"] as? String
                if let model { out["model"] = model }
                // Claude Code says the mode it started in: the one asked for.
                if let mode = options.permissionMode { out["permissionMode"] = mode }
            }
            // (A message another model wrote, as after a fallback, stays its own. A message's name has no "[1m]".)
            if let model, let recorded, var message = out["message"] as? [String: Any], let wrote = message["model"] as? String,
               recorded == wrote || recorded.hasPrefix(wrote + "[") {
                message["model"] = model.split(separator: "[").first.map(String.init) ?? model
                out["message"] = message
            }
            try conversation.addSaid(out, endsTurn: index == last)
            write(out)
        }
    }

    /// Waits, in the middle of a turn, for an interrupt, and answers it;
    /// what else comes meanwhile is taken after the turn, as it came. The
    /// end of stdin ends the wait too.
    private func untilInterrupted() {
        inbox.wait { line in
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  object["type"] as? String == "control_request",
                  (object["request"] as? [String: Any])?["subtype"] as? String == "interrupt" else { return false }
            log("interrupt asked, and taken")
            write(["type": "control_response", "response": ["subtype": "success", "request_id": object["request_id"] as? String ?? "",
                                                            "response": [:] as [String: Any]]])
            return true
        }
    }

    /// A recorded value with this run's own in it: `session_id` the
    /// session's, and in every string `{{session_id}}`, `{{prompt}}` (the
    /// prompt's words), `{{turn}}` (its number), `{{cwd}}` and
    /// `{{attached}}` (each file the prompt attached, as it's read here).
    private func filled(_ value: Any, prompt: String) -> Any {
        switch value {
        case let object as [String: Any]:
            var copy: [String: Any] = [:]
            for (key, inner) in object {
                copy[key] = key == "session_id" ? conversation.sessionID : filled(inner, prompt: prompt)
            }
            return copy
        case let array as [Any]:
            return array.map { filled($0, prompt: prompt) }
        case let text as String:
            return text.replacingOccurrences(of: "{{session_id}}", with: conversation.sessionID)
                .replacingOccurrences(of: "{{prompt}}", with: prompt)
                .replacingOccurrences(of: "{{turn}}", with: String(conversation.prompts))
                .replacingOccurrences(of: "{{cwd}}", with: conversation.cwd)
                .replacingOccurrences(of: "{{attached}}", with: Self.attached(in: prompt))
        default:
            return value
        }
    }

    /// The files `prompt` attached (Visor's "Attached image:" list, a
    /// "- /path" line each, under its words), each as it's read here:
    /// "<path> (<n> bytes)", or "<path> (unreadable)" where this agent
    /// can't read it; "nothing" for none.
    static func attached(in prompt: String) -> String {
        guard let heading = prompt.range(of: "Attached (image|images|file|files):\n", options: [.regularExpression, .backwards]) else {
            return "nothing"
        }
        let paths = prompt[heading.upperBound...].split(separator: "\n").filter { $0.hasPrefix("- /") }.map { String($0.dropFirst(2)) }
        guard !paths.isEmpty else { return "nothing" }
        return paths.map { path in
            guard let data = FileManager.default.contents(atPath: path) else { return "\(path) (unreadable)" }
            return "\(path) (\(data.count) bytes)"
        }.joined(separator: ", ")
    }

    /// A file beside the conversation's (Recording.Line.file), its path and
    /// lines filled in as a said line's are, appended to.
    private func write(_ file: (path: String, lines: [Any]), prompt: String) {
        guard let path = filled(file.path, prompt: prompt) as? String, !path.contains("..") else { return }
        let url = conversation.url.deletingPathExtension().appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var text = Data()
        for line in file.lines {
            guard let data = try? JSONSerialization.data(withJSONObject: filled(line, prompt: prompt), options: [.sortedKeys]) else { continue }
            text += data + Data("\n".utf8)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(text)
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: url.path, contents: text)
        }
        log("wrote \(path)")
    }

    /// A prompt's words: its content, or its text blocks joined.
    static func words(of message: [String: Any]) -> String {
        if let text = message["content"] as? String { return text }
        let parts = message["content"] as? [[String: Any]] ?? []
        return parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
    }

    private func write(_ line: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
}

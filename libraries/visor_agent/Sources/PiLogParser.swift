// pi's session file: a `session` header line, then an append-only tree of
// entries linked by `id`/`parentId` — the conversation's `message`s (user,
// assistant, toolResult), a `session_info` name, and bookkeeping
// (`model_change`, `thinking_level_change`, `usage`, `compaction`, …).
// Read into lines of Claude's shape, so one indexer and one assembler make
// a pi transcript as they make a Claude one. Only the messages are rows:
// the bookkeeping is kept as nodes and says nothing.

import ClaudeTranscript
import Foundation
import VisorProtocol
import VisorSystem

final class PiLogParser: LinearLogParser, AgentLogParser {
    func lines(in data: Data) -> [ClaudeLine] {
        Self.objects(in: data).map { object in
            let type = object["type"] as? String ?? ""
            let timestamp = object["timestamp"] as? String
            let key = object["id"] as? String
            // The header names the session, its folder and when it began:
            // consumed by the locator, no row of its own.
            guard type != "session" else {
                return line(key: "pi-session", type: "session", record: { _ in nil }, timestamp: timestamp)
            }
            let said = object["message"] as? [String: Any] ?? [:]
            let role = type == "message" ? said["role"] as? String : nil
            return line(key: key, type: role ?? type, record: { key in
                switch role {
                case "user":
                    let text = Self.text(said["content"])
                    // pi's own prompt and tool bookkeeping comes through as
                    // the user ("<tools>…"), as Codex's context does.
                    guard !Self.isContext(text) else { return nil }
                    return .user(text: text, images: Self.images(said["content"]))
                case "assistant":
                    let blocks = Self.blocks(said["content"])
                    guard !blocks.isEmpty else { return nil }
                    return .assistant(messageID: message(key), blocks: blocks, stopReason: said["stopReason"] as? String,
                                      model: Self.model(said), usage: Self.usage(said))
                case "toolResult":
                    return .toolResult(toolUseID: said["toolCallId"] as? String, text: Self.text(said["content"]),
                                       images: Self.images(said["content"]), isError: said["isError"] as? Bool ?? false)
                default:
                    break
                }
                switch type {
                case "session_info":
                    guard let name = object["name"] as? String, !name.isEmpty else { return nil }
                    return .title(name)
                default:
                    // model_change, thinking_level_change, usage, compaction,
                    // label, context_edit, custom, branch_summary: no row.
                    return nil
                }
            }, timestamp: timestamp)
        }
    }

    /// Whether a user message is pi's own context rather than the
    /// person's words.
    static func isContext(_ text: String) -> Bool {
        text.isEmpty || text.hasPrefix("<")
    }

    /// The words of a message's content: a plain string, or its text
    /// blocks, one to a line.
    static func text(_ content: Any?) -> String {
        if let text = content as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let parts = content as? [[String: Any]] else { return "" }
        return parts.compactMap { part in part["type"] as? String == "text" ? part["text"] as? String : nil }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The pictures a message carries (base64, with their type).
    static func images(_ content: Any?) -> [ClaudeImage] {
        guard let parts = content as? [[String: Any]] else { return [] }
        return parts.compactMap { part in
            guard part["type"] as? String == "image", let data = part["data"] as? String else { return nil }
            return ClaudeImage(base64: data, mediaType: part["mimeType"] as? String)
        }
    }

    /// An assistant message's blocks, as Claude's: its words, its thinking
    /// (which says only that it thought) and its tool calls, whose
    /// arguments are kept as JSON text.
    static func blocks(_ content: Any?) -> [ClaudeBlock] {
        guard let parts = content as? [[String: Any]] else { return [] }
        return parts.compactMap { part in
            switch part["type"] as? String {
            case "text":
                guard let text = part["text"] as? String, !text.isEmpty else { return nil }
                return .text(text)
            case "thinking":
                return .thinking
            case "toolCall":
                let name = part["name"] as? String ?? "tool"
                return .toolUse(id: part["id"] as? String ?? name, name: name, inputJSON: Self.json(part["arguments"]))
            default:
                return nil
            }
        }
    }

    /// A tool call's arguments as JSON text (`{}` when it has none).
    static func json(_ value: Any?) -> String {
        guard let value else { return "{}" }
        if let text = value as? String { return text }
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The model a message ran on: its id, with the provider that served
    /// it where the id does not name one.
    static func model(_ message: [String: Any]) -> String? {
        guard let id = message["model"] as? String, !id.isEmpty else { return nil }
        guard let provider = message["provider"] as? String, !provider.isEmpty else { return id }
        return "\(provider)/\(id)"
    }

    static func usage(_ message: [String: Any]) -> ClaudeUsage? {
        guard let usage = message["usage"] as? [String: Any] else { return nil }
        return ClaudeUsage(input: usage["input"] as? Int ?? 0, cacheCreation: usage["cacheWrite"] as? Int ?? 0,
                           cacheRead: usage["cacheRead"] as? Int ?? 0, output: usage["output"] as? Int ?? 0)
    }
}

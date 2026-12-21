import Foundation

/// The conversation's file, as Claude Code keeps it: one JSON record per
/// line under `projects/<the folder's name>/<session>.jsonl`
/// (ClaudeProjectFolder), each with its `uuid`, its `parentUuid` (the one
/// before), the session, the folder and the time: the person's prompt,
/// then each `assistant` and `user` (tool result) line the turn says, in
/// the order said. A said line's record has the line's own `uuid`, as
/// Claude Code's has (a uuid the file holds already, or none, a new one).
final class Conversation {
    let sessionID: String
    let cwd: String
    let url: URL
    /// How many prompts the file has: the next is answered with the turn
    /// after (Recording.turn).
    private(set) var prompts = 0
    private var lastUUID: String?
    /// The uuids the file holds.
    private var uuids: Set<String> = []
    private let version = "2.1.0-fake"

    enum Problem: Error, CustomStringConvertible {
        case noConversation(String)
        case unwritable(String)

        var description: String {
            switch self {
            // Claude Code's own words, for a session it can't find.
            case .noConversation(let id): "No conversation found with session ID: \(id)"
            case .unwritable(let path): "fake-claude can't write \(path)"
            }
        }
    }

    /// A new conversation, or the one `resume` names (looked for only where
    /// Claude Code looks: under this folder's name), copied under an id of
    /// its own when `fork`.
    init(resume: String?, fork: Bool, cwd: String) throws(Problem) {
        self.cwd = cwd
        guard let resume else {
            sessionID = UUID().uuidString.lowercased()
            url = ClaudeProjectFolder.conversation(sessionID, cwd: cwd)
            return
        }
        let found = ClaudeProjectFolder.conversation(resume, cwd: cwd)
        guard let data = FileManager.default.contents(atPath: found.path) else { throw .noConversation(resume) }
        sessionID = fork ? UUID().uuidString.lowercased() : resume
        url = ClaudeProjectFolder.conversation(sessionID, cwd: cwd)
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            if let uuid = object["uuid"] as? String {
                lastUUID = uuid
                uuids.insert(uuid)
            }
            if Self.isPrompt(object) { prompts += 1 }
        }
        if fork { try write(data) }
    }

    /// Whether a record is a prompt of the person's: a `user` record that
    /// isn't a tool's result.
    static func isPrompt(_ object: [String: Any]) -> Bool {
        guard object["type"] as? String == "user", let message = object["message"] as? [String: Any] else { return false }
        if message["content"] is String { return true }
        let parts = message["content"] as? [[String: Any]] ?? []
        return !parts.contains { $0["type"] as? String == "tool_result" }
    }

    /// The person's prompt, as stdin brought it (its `message`).
    func addPrompt(_ message: [String: Any]) throws(Problem) {
        prompts += 1
        try add(["type": "user", "message": message])
    }

    /// A line the turn says: kept when it's a message (`assistant`, or a
    /// `user` tool result), as Claude Code keeps those. An assistant's
    /// message said with no stop reason (as stream JSON says each one) is
    /// kept with the one Claude Code writes in its file: `tool_use` when it
    /// ends with a tool's call, `end_turn` when it ends the turn
    /// (`endsTurn`), else none.
    func addSaid(_ line: [String: Any], endsTurn: Bool = false) throws(Problem) {
        guard let type = line["type"] as? String, type == "assistant" || type == "user", var message = line["message"] else { return }
        if type == "assistant", var fields = message as? [String: Any], fields["stop_reason"] as? String == nil {
            let last = (fields["content"] as? [[String: Any]])?.last?["type"] as? String
            if last == "tool_use" {
                fields["stop_reason"] = "tool_use"
            } else if endsTurn {
                fields["stop_reason"] = "end_turn"
            }
            message = fields
        }
        var record: [String: Any] = ["type": type, "message": message]
        if type == "assistant" { record["requestId"] = "req_fake_\(prompts)" }
        if let result = line["tool_use_result"] { record["toolUseResult"] = result }
        try add(record, uuid: line["uuid"] as? String)
    }

    private func add(_ fields: [String: Any], uuid said: String? = nil) throws(Problem) {
        var record = fields
        let uuid = said.flatMap { uuids.contains($0) ? nil : $0 } ?? UUID().uuidString.lowercased()
        uuids.insert(uuid)
        record["uuid"] = uuid
        record["parentUuid"] = lastUUID ?? NSNull()
        record["isSidechain"] = false
        record["userType"] = "external"
        record["cwd"] = cwd
        record["sessionId"] = sessionID
        record["version"] = version
        record["timestamp"] = ISO8601DateFormatter().string(from: Date())
        lastUUID = uuid
        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            throw .unwritable(url.path)
        }
        try write(data + Data("\n".utf8))
    }

    private func write(_ data: Data) throws(Problem) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw Problem.unwritable(url.path) }
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            throw .unwritable(url.path)
        }
    }
}

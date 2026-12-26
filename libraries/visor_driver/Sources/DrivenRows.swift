// A driven session's rows as the host path makes them from the harness's
// own file (TranscriptAssembler), from what its wrapper says of each
// (agent_protocol 0.10.0's TranscriptEntry detail): an assistant message's
// rows put back together from its blocks' (its words, then its calls' lines,
// a new row when words follow calls, by the message's id), each tool's
// result a row of its own with its pictures, a user's message with what it
// attached. So a session shows the same whether its agent runs here or
// under a wrapper, native or in a container. Thinking is carried, and
// shown as the host path shows it: not at all.
//
// The pictures come up before the rows that name them (WrapperMessage
// .image, in pieces of 1 MiB at most), each kept by its digest as the host
// path keeps one (AgentImages); a row names one by its digest, found again
// after a restart, when its wrapper may have let its bytes go.
//
// A wrapper older than 0.10.0 says only words and labels: its rows are as
// before (DrivenProcess.row).

import AgentProtocol
import ClaudeTranscript
import Foundation
import VisorAgent
import VisorProtocol
import VisorServer
import VisorSystem

struct DrivenRows {
    /// The rows of each message so far, in the order they came: each
    /// row's id and its blocks (the thinking before it, and its words or
    /// call).
    private var messages: [String: [(id: String, blocks: [ClaudeBlock])]] = [:]
    /// The messages, oldest first: a message is finished long before
    /// `messagesKept` more have begun.
    private var order: [String] = []
    static let messagesKept = 64
    /// A picture coming up in pieces: its bytes so far, by its digest and
    /// name.
    private var coming: [String: Data] = [:]
    /// Pictures larger than this aren't taken (a wrapper sends none).
    static let pictureLimit = 24 * 1024 * 1024

    /// Visor's rows for `entries`, in order (the same row again replaces it).
    mutating func rows(for entries: [AgentProtocol_V1_TranscriptEntry], harness: String) -> [TranscriptEntry] {
        var out: [TranscriptEntry] = []
        for entry in entries {
            for row in rows(for: entry, harness: harness) {
                if let index = out.firstIndex(where: { $0.id == row.id }) { out[index] = row } else { out.append(row) }
            }
        }
        return out
    }

    private mutating func rows(for entry: AgentProtocol_V1_TranscriptEntry, harness: String) -> [TranscriptEntry] {
        if entry.hasToolResult { return [Self.result(entry)] }
        if entry.role == .user { return Self.user(entry) }
        guard entry.role == .assistant, !entry.messageID.isEmpty else { return [DrivenProcess.row(entry)] }
        let message = entry.messageID
        var blocks: [ClaudeBlock] = entry.thinking.isEmpty ? [] : [.thinking]
        if entry.hasToolUse {
            blocks.append(Self.call(entry, harness: harness))
        } else if !entry.text.isEmpty {
            blocks.append(.text(entry.text))
        }
        if messages[message] == nil {
            order.append(message)
            if order.count > Self.messagesKept { messages[order.removeFirst()] = nil }
        }
        var rows = messages[message] ?? []
        if let index = rows.firstIndex(where: { $0.id == entry.id }) { rows[index].blocks = blocks } else { rows.append((entry.id, blocks)) }
        messages[message] = rows
        // The message's records again, a row's each, as the host path
        // reads them from the file one at a time: its rows as it makes them.
        var assembler = TranscriptAssembler()
        var made: [TranscriptEntry] = []
        for row in rows {
            let record = ClaudeRecord(uuid: row.id, kind: .assistant(messageID: message, blocks: row.blocks, stopReason: nil, model: nil, usage: nil),
                                      timestamp: entry.hasTime ? Self.timestamp(entry.time.date) : nil)
            for piece in assembler.rows(for: record) {
                if let index = made.firstIndex(where: { $0.id == piece.id }) { made[index] = piece } else { made.append(piece) }
            }
        }
        return made
    }

    /// A call as the host path reads it from the harness's file: Claude's
    /// by its name and input; Codex's as its rollout gives Visor one, by
    /// its line (CodexRolloutParser), its name before the colon.
    private static func call(_ entry: AgentProtocol_V1_TranscriptEntry, harness: String) -> ClaudeBlock {
        let use = entry.toolUse
        guard AgentRoute.family(of: harness).agent == .codex else { return .toolUse(id: use.id, name: use.name, inputJSON: use.inputJson.isEmpty ? "{}" : use.inputJson) }
        let label = entry.activities.first ?? use.name
        let parts = label.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let input = parts.count > 1 ? ["description": parts[1]] : [String: String]()
        let json = (try? JSONSerialization.data(withJSONObject: input)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return .toolUse(id: use.id, name: parts.first ?? use.name, inputJSON: json)
    }

    /// A tool's result, as the host path's: its first 400 characters, and
    /// its pictures where they are kept.
    private static func result(_ entry: AgentProtocol_V1_TranscriptEntry) -> TranscriptEntry {
        let paths = entry.images.compactMap { picture in
            AgentImages.existing(digest: picture.digest, mediaType: picture.mediaType, name: picture.name.isEmpty ? nil : picture.name)
        }
        return TranscriptEntry(id: "tool-file-" + entry.id, role: .tool, text: String(entry.toolResult.text.prefix(400)),
                               toolName: "tool_result", images: paths, imageSizes: AgentImages.pixelSizes(paths: paths))
    }

    /// A user's message, as the host path's: what it attached (the paths
    /// under its words) as its pictures. Its id is the message's own, as
    /// it was sent.
    private static func user(_ entry: AgentProtocol_V1_TranscriptEntry) -> [TranscriptEntry] {
        let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let (words, attached) = TranscriptAssembler.attachments(in: trimmed)
        // `/goal <condition>`: its card under it, as the agent's log once
        // gave it (the wrapper passes on the message alone).
        if attached.isEmpty, let card = TranscriptEntry.goalCard(for: trimmed, after: entry.id) { return [DrivenProcess.row(entry), card] }
        guard !attached.isEmpty else { return [DrivenProcess.row(entry)] }
        return [TranscriptEntry(id: entry.id, role: .user, text: words, images: attached, imageSizes: AgentImages.pixelSizes(paths: attached))]
    }

    /// A piece of a picture: kept, once it is whole and its bytes are its
    /// digest's. A piece out of order starts it again.
    mutating func take(_ part: AgentProtocol_V1_ImagePart) {
        let key = part.digest + "/" + part.name
        let name = part.name.isEmpty ? nil : part.name
        guard part.size > 0, part.size <= Self.pictureLimit else { return }
        if part.offset == 0 {
            // One kept already (a reconnection's) is taken no further.
            guard AgentImages.existing(digest: part.digest, mediaType: part.mediaType, name: name) == nil else {
                coming[key] = nil
                return
            }
            coming[key] = Data()
        }
        guard var bytes = coming[key], Int64(bytes.count) == part.offset else {
            coming[key] = nil
            return
        }
        bytes.append(part.data)
        guard Int64(bytes.count) >= part.size else {
            coming[key] = bytes
            return
        }
        coming[key] = nil
        let digest = SHA256.hash(bytes).map { String(format: "%02x", $0) }.joined()
        guard Int64(bytes.count) == part.size, digest == part.digest.lowercased() else {
            VisorServer.log("driver: a picture's bytes aren't its digest (\(part.digest.prefix(12))): left out")
            return
        }
        _ = AgentImages.save(data: bytes, mediaType: part.mediaType, name: name)
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

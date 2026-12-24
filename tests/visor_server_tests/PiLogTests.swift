// pi's session file reads into the same rows Codex's rollout does: its
// header names the session and says nothing, its messages are the rows (the
// assistant's words and its calls one message, a tool's answer its own), and
// its own bookkeeping — model changes, the session's name — keeps as nodes
// that draw nothing.

import ClaudeTranscript
import Foundation
@testable import VisorAgent
import VisorProtocol
import Testing

extension ServerTests {
@Suite @MainActor final class PiLogTests {
    init() { TestPlatform.install() }

    private func jsonl(_ objects: [[String: Any]]) -> Data {
        Data(objects.map { String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n").utf8)
    }

    @Test func testAPiSessionReadsAsRows() {
        let data = jsonl([
            ["type": "session", "id": "s1", "timestamp": "2026-12-11T01-33-45-258Z", "cwd": "/Users/a/app"],
            ["type": "message", "id": "u1", "parentId": "s1", "timestamp": "2026-12-11T01-33-46-000Z",
             "message": ["role": "user", "content": "List the folder"]],
            ["type": "message", "id": "a1", "parentId": "u1", "timestamp": "2026-12-11T01-33-47-000Z",
             "message": ["role": "assistant", "provider": "anthropic", "model": "claude-sonnet-4-5", "stopReason": "toolUse",
                         "usage": ["input": 10, "output": 4, "cacheRead": 2, "cacheWrite": 0],
                         "content": [["type": "thinking", "thinking": "The folder, then its files."],
                                     ["type": "text", "text": "Listing it."],
                                     ["type": "toolCall", "id": "c1", "name": "bash", "arguments": ["command": "ls -la"]]]]],
            ["type": "message", "id": "t1", "parentId": "a1",
             "message": ["role": "toolResult", "toolCallId": "c1", "isError": false,
                         "content": [["type": "text", "text": "a.txt"]]]],
            ["type": "model_change", "id": "m1", "parentId": "t1", "provider": "anthropic", "modelId": "claude-opus-4"],
            ["type": "session_info", "id": "n1", "parentId": "m1", "name": "The folder"],
            ["type": "message", "id": "a2", "parentId": "n1",
             "message": ["role": "assistant", "provider": "anthropic", "model": "claude-sonnet-4-5",
                         "content": [["type": "text", "text": "One file."]]]],
        ])
        let lines = PiLogParser().lines(in: data)
        // A list, each line after the last, the header's own key first.
        #expect(lines.map(\.parentUuid) == [nil, "pi-session", "u1", "a1", "t1", "m1", "n1"])
        #expect(lines.map(\.type) == ["session", "user", "assistant", "user", "model_change", "session_info", "assistant"])
        // The header is the locator's, not a record: no row of its own.
        #expect(lines.first?.record == nil)

        let rows = TranscriptAssembler.rows(in: lines.compactMap(\.record))
        // The words and the call after them are one message; the tool's
        // answer its own row; the next words a new message. The thinking says
        // nothing, and the model change and the session's name are no rows.
        #expect(rows.map(\.role) == [.user, .assistant, .tool, .assistant])
        #expect(rows.map(\.text) == ["List the folder", "Listing it.", "a.txt", "One file."])
        #expect(rows[1].activities == ["bash: ls -la"])
        #expect(rows[2].toolName == "tool_result")
        // Rows keep the log's ids.
        #expect(rows[0].id == "user-file-u1")
        #expect(rows[3].id == "a2")
        // The session's name is a title, read and drawn as none.
        if case .title(let name)? = lines[5].record?.kind {
            #expect(name == "The folder")
        } else {
            Issue.record("the session's name is not a title: \(String(describing: lines[5].record))")
        }
    }

    /// pi's own prompt and tool bookkeeping come through as the user
    /// ("<tools>…"): what the person typed, and only that, is a row.
    @Test func testPiOwnContextIsNoRow() {
        let data = jsonl([
            ["type": "message", "id": "u0", "message": ["role": "user", "content": "<tools>\n…\n</tools>"]],
            ["type": "message", "id": "u1", "message": ["role": "user", "content": "List the folder"]],
        ])
        let rows = TranscriptAssembler.rows(in: PiLogParser().lines(in: data).compactMap(\.record))
        #expect(rows.map(\.text) == ["List the folder"])
    }

    /// A file of nothing but bookkeeping: nodes, and no row at all.
    @Test func testABookkeepingOnlyFileIsNoRows() {
        let data = jsonl([
            ["type": "session", "id": "s1"],
            ["type": "usage", "id": "x1", "parentId": "s1", "usage": ["input": 1]],
            ["type": "thinking_level_change", "id": "x2", "parentId": "x1", "level": "high"],
            ["type": "compaction", "id": "x3", "parentId": "x2", "summary": "…"],
        ])
        #expect(PiLogParser().lines(in: data).compactMap(\.record).isEmpty)
    }
}
}

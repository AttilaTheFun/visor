// fake-claude as Visor and agent-wrapper start it, run as a program: its
// partial messages only when asked for, its conversation kept where Claude
// Code keeps it (a folder with a space, a dot and an underscore), resumed
// from there and only from there, and a recording of a run that plays back
// as the run did.

import Foundation
import Testing

/// What a run of fake-claude said.
private struct Run {
    var lines: [[String: Any]]
    var status: Int32
    var errors: String

    /// The types of what it said, in order: "system", "stream_event", …
    var types: [String] { lines.compactMap { $0["type"] as? String } }
    var session: String? { lines.first { $0["type"] as? String == "system" }?["session_id"] as? String }
    var result: String? { lines.last { $0["type"] as? String == "result" }?["result"] as? String }
}

@Suite(.serialized) final class FakeClaudeTests {
    private let root: URL
    private let config: URL
    private let fake: String
    private let fixture: String
    private let signedOutFixture: String
    private static let streamJSON = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]

    init() throws {
        // A fake-claude that has ended (a resume it can't find) has closed
        // its stdin: a prompt written after that fails, rather than end
        // the tests' own process.
        signal(SIGPIPE, SIG_IGN)
        root = URL(fileURLWithPath: "/tmp/fake-claude-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        config = root.appendingPathComponent("claude", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let environment = ProcessInfo.processInfo.environment
        let runfiles = try #require(environment["TEST_SRCDIR"], "run under bazel test")
        fake = runfiles + "/" + (try #require(environment["FAKE_CLAUDE"]))
        fixture = runfiles + "/" + (try #require(environment["RECORDING"]))
        signedOutFixture = runfiles + "/" + (try #require(environment["SIGNED_OUT_RECORDING"]))
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// fake-claude in `cwd` with `arguments`, sent each of `prompts`, then
    /// `after` as they are.
    private func run(_ arguments: [String], in cwd: URL, prompts: [String], recording: String? = nil,
                     after: [String] = [], extra: [String: String] = [:]) throws -> Run {
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: fake)
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        var environment = ProcessInfo.processInfo.environment
        environment["CLAUDE_CONFIG_DIR"] = config.path
        environment["FAKE_CLAUDE_RECORDING"] = recording ?? fixture
        environment["FAKE_CLAUDE_PACE"] = "0"
        process.environment = environment.merging(extra) { $1 }
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        for prompt in prompts {
            let line: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": prompt]]]]
            // One that has ended (a resume it can't find) has closed its
            // stdin: the write fails (EPIPE), and is let go.
            try? input.fileHandleForWriting.write(contentsOf: try JSONSerialization.data(withJSONObject: line) + Data("\n".utf8))
        }
        for line in after { try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
        try input.fileHandleForWriting.close()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        let complaints = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let lines = String(decoding: said, as: UTF8.self).split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
        return Run(lines: lines, status: process.terminationStatus, errors: String(decoding: complaints, as: UTF8.self))
    }

    @Test func partialMessagesAreSaidOnlyWhenAskedFor() throws {
        let folder = root.appendingPathComponent("plain")
        let whole = try run(Self.streamJSON, in: folder, prompts: ["hello"])
        #expect(whole.status == 0, "\(whole.errors)")
        #expect(!whole.types.contains("stream_event"))
        #expect(whole.types.first == "system" && whole.types.last == "result")
        #expect(whole.types.filter { $0 == "assistant" }.count == 4, "thinking, words, the tool, the reply: \(whole.types)")
        #expect(whole.result == "Replied to turn 1: hello")

        let partial = try run(Self.streamJSON + ["--include-partial-messages"], in: folder, prompts: ["hello"])
        #expect(partial.types.contains("stream_event"))
        #expect(partial.types.filter { $0 != "stream_event" } == whole.types, "the same whole lines besides")
        let started = partial.lines.compactMap { line -> String? in
            guard let event = line["event"] as? [String: Any], event["type"] as? String == "content_block_start" else { return nil }
            return (event["content_block"] as? [String: Any])?["type"] as? String
        }
        #expect(started == ["thinking", "text", "tool_use", "text"])
    }

    @Test func itSaysItStartedInThePermissionModeAskedFor() throws {
        let folder = root.appendingPathComponent("modes")
        let mode = { (run: Run) in run.lines.first { $0["subtype"] as? String == "init" }?["permissionMode"] as? String }
        let asked = try run(Self.streamJSON + ["--permission-mode", "auto"], in: folder, prompts: ["hello"])
        #expect(asked.status == 0, "\(asked.errors)")
        #expect(mode(asked) == "auto")
        let recorded = try run(Self.streamJSON, in: folder, prompts: ["hello"])
        #expect(mode(recorded) == "bypassPermissions", "the recording's own when none is asked for")
    }

    @Test func theConversationIsKeptWhereClaudeCodeKeepsItAndResumedFromThere() throws {
        let folder = root.appendingPathComponent("Application Support/my_project.d", isDirectory: true)
        let first = try run(Self.streamJSON, in: folder, prompts: ["one", "two"])
        #expect(first.result == "Replied to turn 2: two")
        let session = try #require(first.session)
        // Every character but an ASCII letter or digit as "-", written out
        // here by hand.
        let name = root.path.replacingOccurrences(of: "/", with: "-") + "-Application-Support-my-project-d"
        let file = config.appendingPathComponent("projects/\(name)/\(session).jsonl")
        let records = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
        #expect(records.map { $0["type"] as? String ?? "" } == Array(repeating: ["user", "assistant", "assistant", "assistant", "user", "assistant"], count: 2).flatMap { $0 })
        #expect(records.allSatisfy { $0["sessionId"] as? String == session && $0["cwd"] as? String == folder.path })
        // As Claude Code writes them: none on a message that goes on, the
        // tool's call's and the turn's end on the last of each.
        let stops = records.filter { $0["type"] as? String == "assistant" }.map {
            ($0["message"] as? [String: Any])?["stop_reason"] as? String ?? "none"
        }
        #expect(stops == Array(repeating: ["none", "none", "tool_use", "end_turn"], count: 2).flatMap { $0 })
        let uuids = records.map { $0["uuid"] as? String ?? "" }
        #expect(zip(records.dropFirst(), uuids).allSatisfy { $0["parentUuid"] as? String == $1 }, "each the child of the one before")

        let resumed = try run(Self.streamJSON + ["--resume", session], in: folder, prompts: ["three"])
        #expect(resumed.session == session)
        #expect(resumed.result == "Replied to turn 3: three", "the turn after the file's two")
    }

    /// `auth login` as Claude Code says it, with a code from stdin.
    private func login(code: String) throws -> (said: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: fake)
        process.arguments = ["auth", "login"]
        var environment = ProcessInfo.processInfo.environment
        environment["CLAUDE_CONFIG_DIR"] = config.path
        process.environment = environment
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        input.fileHandleForWriting.write(Data((code + "\n").utf8))
        try input.fileHandleForWriting.close()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(decoding: said, as: UTF8.self), process.terminationStatus)
    }

    /// Signed out, its turns are the signed-out recording's; `auth login`
    /// without a code leaves it so, and with one signs it in, its turns
    /// the recording's from then on.
    @Test func signedOutUntilAuthLoginTakesACode() throws {
        let folder = root.appendingPathComponent("signed-out")
        let signedOut = ["FAKE_CLAUDE_SIGNED_OUT_RECORDING": signedOutFixture]
        let before = try run(Self.streamJSON, in: folder, prompts: ["hi"], extra: signedOut)
        #expect(before.result == "Not logged in · Please run /login")
        #expect(before.lines.last?["is_error"] as? Bool == true)
        #expect(before.lines.contains { $0["error"] as? String == "authentication_failed" })

        let none = try login(code: "")
        #expect(none.status == 1)
        #expect(none.said.contains("https://claude.ai/oauth/authorize?fake-claude=1\n"), "the page, a line of its own: \(none.said)")
        #expect(try run(Self.streamJSON, in: folder, prompts: ["hi"], extra: signedOut).result == "Not logged in · Please run /login")

        let signed = try login(code: "fake-code#state")
        #expect(signed.status == 0, "\(signed.said)")
        #expect(signed.said.contains("Paste code here if prompted > "))
        let after = try run(Self.streamJSON, in: folder, prompts: ["hi"], extra: signedOut)
        #expect(after.result == "Replied to turn 1: hi", "signed in: the recording's turn")
    }

    @Test func aConversationNotWhereClaudeCodeLooksIsNotFound() throws {
        let folder = root.appendingPathComponent("with space")
        let first = try run(Self.streamJSON, in: folder, prompts: ["one"])
        let session = try #require(first.session)
        // Moved under the name that keeps the space (visor#592's).
        let projects = config.appendingPathComponent("projects")
        let right = projects.appendingPathComponent(root.path.replacingOccurrences(of: "/", with: "-") + "-with-space")
        let wrong = projects.appendingPathComponent(root.path.replacingOccurrences(of: "/", with: "-") + "-with space")
        try FileManager.default.moveItem(at: right, to: wrong)
        let resumed = try run(Self.streamJSON + ["--resume", session], in: folder, prompts: ["two"])
        #expect(resumed.status == 1)
        #expect(resumed.errors.contains("No conversation found with session ID: \(session)"), "\(resumed.errors)")
    }

    /// A turn that never ends by itself: nothing after its wait is said
    /// until an interrupt, and a prompt that came meanwhile is the next
    /// turn's.
    @Test func aTurnWaitsForAnInterrupt() throws {
        let recording = root.appendingPathComponent("endless.jsonl")
        try Data(#"""
            {"in":{"type":"user"}}
            {"out":{"type":"system","subtype":"status","status":"compacting"}}
            {"until":"interrupt"}
            {"out":{"type":"result","result":"stopped {{prompt}}"}}
            {"in":{"type":"user"}}
            {"out":{"type":"result","result":"answered {{prompt}}"}}
            """#.utf8).write(to: recording)
        let interrupt = #"{"type":"control_request","request_id":"r1","request":{"subtype":"interrupt"}}"#
        let played = try run(Self.streamJSON, in: root.appendingPathComponent("endless"), prompts: ["one", "two"],
                             recording: recording.path, after: [interrupt])
        #expect(played.types == ["system", "control_response", "result", "result"], "\(played.errors)")
        #expect(played.lines.compactMap { $0["result"] as? String } == ["stopped one", "answered two"])
    }

    @Test func aRecordedRunPlaysBackAsItRan() throws {
        let folder = root.appendingPathComponent("recorded")
        let recording = root.appendingPathComponent("run.jsonl").path
        let arguments = Self.streamJSON + ["--include-partial-messages"]
        // The "real" claude is fake-claude, playing the fixture.
        let recorded = try run(arguments, in: folder, prompts: ["look"],
                               extra: ["FAKE_CLAUDE_RECORD": recording, "FAKE_CLAUDE_REAL": fake])
        #expect(recorded.status == 0, "\(recorded.errors)")
        #expect(recorded.result == "Replied to turn 1: look", "passed through")
        let records = try String(contentsOfFile: recording, encoding: .utf8).split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
        #expect(records.filter { $0["in"] != nil }.count == 1)
        #expect(records.filter { $0["out"] != nil }.count == recorded.lines.count)
        #expect(FileManager.default.fileExists(atPath: recording + ".conversation.jsonl"), "its conversation beside it")

        let played = try run(arguments, in: root.appendingPathComponent("played"), prompts: ["look"], recording: recording)
        #expect(played.types == recorded.types)
        #expect(played.result == recorded.result)
        #expect(played.session != recorded.session, "a session of its own")
    }
}

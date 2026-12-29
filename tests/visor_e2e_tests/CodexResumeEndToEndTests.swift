// A Codex thread its next agent can't have (fake-codex refuses it): the
// person is told why, nothing is started over and over, and the message
// sent meanwhile goes over, once, when the agent can be started again.

import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    @Test func aCodexThreadThatIsRefusedIsSaidAndItsMessageKept() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        let codexLog = root.appendingPathComponent("fake-codex.log").path
        let recording = root.appendingPathComponent("recording.json")
        let giving = try Data(contentsOf: URL(fileURLWithPath: try Self.runfile("CODEX_RECORDING")))
        var refusing = try #require(try JSONSerialization.jsonObject(with: giving) as? [String: Any])
        refusing["refusals"] = -1
        try giving.write(to: recording)
        let script = root.appendingPathComponent("bin/codex")
        let body = "#!/bin/sh\nexec '\(try Self.runfile("FAKE_CODEX"))' \"$@\" '\(recording.path)' '\(codexLog)'\n"
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try await start()
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .codex, cwd: "~", title: "Codex refused", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))
        let codexSaid = { (try? String(contentsOfFile: codexLog, encoding: .utf8)) ?? "" }
        let turnsSaying = { (words: String) in codexSaid().split(separator: "\n").filter { $0.contains("\"turn/start\"") && $0.contains(words) }.count }

        client.send(.send(session: session, text: "list the files"))
        let wrapper = try #require(await dialledIn(session), "\(said)\nfake-codex:\n\(codexSaid())")
        let first = await eventually { client.turns[session]?.last == "idle" && turnsSaying("list the files") == 1 ? true : nil }
        try #require(first == true, "the first turn\n\(said)\nfake-codex:\n\(codexSaid())")

        server.stopAgent(record)
        #expect(await gone(wrapper.pid), "Stop Agent ended the wrapper")
        try JSONSerialization.data(withJSONObject: refusing).write(to: recording)
        client.send(.send(session: session, text: "sent while refused"))
        server.startAgent(record)

        let stopped = await eventually(40) { record.info.agentState == .stopped && record.notice != nil ? true : nil }
        try #require(stopped == true, "stopped, not started without end: \(record.info.agentState)\n\(said)\nfake-codex:\n\(codexSaid())")
        let notice = record.notice ?? ""
        #expect(notice.contains("Codex could not resume the thread: no rollout found"), "why: \(notice)")
        #expect(record.info.queued == ["sent while refused"], "the message waits: \(record.info.queued) \(record.unwritten.map(\.text))\n\(said)")
        #expect(turnsSaying("sent while refused") == 0)

        try giving.write(to: recording)
        server.startAgent(record)
        let went = await eventually(30) { turnsSaying("sent while refused") > 0 && client.turns[session]?.last == "idle" ? true : nil }
        #expect(went == true, "it goes over with the next start\n\(said)\nfake-codex:\n\(codexSaid())")
        #expect(turnsSaying("sent while refused") == 1, "once")
        let shown = record.entries.filter { $0.role == .user && $0.text == "sent while refused" }
        #expect(shown.count == 1, "one row in the chat: \(record.entries.map(\.text))")
        #expect(record.info.queued.isEmpty && record.info.delivered.isEmpty && record.unwritten.isEmpty, "and nowhere else")
    }
}

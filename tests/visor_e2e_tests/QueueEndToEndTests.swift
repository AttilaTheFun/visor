// Messages sent while a native session's agent works under agent-wrapper wait
// in Visor's queue and go over one turn at a time: the turn running a tool
// is never stopped to reach the next, and no interrupt reaches the agent. A
// stop is Claude Code's Esc, which ends every tool still running, background
// subagents' too: a session lost five of them to a second message waiting.

import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    @Test func queuedMessagesNeverInterruptARunningTool() async throws {
        setenv("FAKE_CLAUDE_RECORDING", try Self.runfile("LONG_TOOL_RECORDING"), 1)
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        try await start()
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Queue under a tool", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))
        client.send(.send(session: session, text: "first"))
        let running = { (said: String) in said.hasPrefix("waiting tool:Bash") && said.contains("long-tool-1") }
        let toolRuns = await eventually(30) { client.timeline[session]?.contains { running($0.said) } == true ? true : nil }
        try #require(toolRuns == true, "the first turn's tool told as running: \(client.turns[session] ?? [])\n\(said)")

        // Two more while the tool runs: both wait in Visor's queue.
        client.send(.send(session: session, text: "second"))
        client.send(.send(session: session, text: "third"))
        let queued = await eventually(5) { record.info.queued.count == 2 ? true : nil }
        #expect(queued == true, "both wait: \(record.info.queued)")

        // Each answered in turn, the first after its tool ran to its end.
        for (turn, text) in [(1, "first"), (2, "second"), (3, "third")] {
            let reply = await eventually(30) { client.replies(session, containing: "Replied to turn \(turn): \(text)").first }
            try #require(reply != nil, "turn \(turn) answered\n\(said)")
        }
        let log = (try? String(contentsOf: fakeLog, encoding: .utf8)) ?? ""
        #expect(!log.contains("interrupt asked"), "no interrupt reached the agent:\n\(log)")
        #expect(record.info.queued.isEmpty)
        server.stopAgent(record)
    }
}

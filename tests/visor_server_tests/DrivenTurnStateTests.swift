// A driven session's turn state, as the server tells it from what its
// wrapper says (agent_protocol's EphemeralState, through DrivenProcess):
// thinking, responding once words begin (EphemeralState.responding, as a
// native harness's first streamed piece), waiting on a tool from its call's
// start (its line again once its label comes), thinking again after its
// result, and idle at the turn's end: as a native session's.

import AgentProtocol
import Foundation
@testable import VisorAgent
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class DrivenTurnStateTests {
    private var server: VisorServer!
    private var root: URL!

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-driven-turn-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: ServerTestCase.freePort())
        // Each change as it is told: no tool call held (TurnPacerTests).
        server.toolHeld = .zero
    }

    isolated deinit {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// The record's turn in a few words, once it is `expected` (its
    /// process's events reach the server on a stream of their own), or as
    /// it stands after two seconds.
    private func turn(of record: SessionRecord, becomes expected: String) async -> String {
        for _ in 0..<200 {
            if ServerTests.TurnStateTests.said(record.currentTurn) == expected { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return ServerTests.TurnStateTests.said(record.currentTurn)
    }

    @Test func aDrivenTurnGoesThroughItsStatesAsANativeOneDoes() async {
        let process = DrivenProcess()
        let record = server.takeDriven(SessionInfo(id: "driven-turn", agent: .claude, cwd: "/tmp", title: "Turn", created: 0),
                                       process: process)
        func state(_ change: (inout AgentProtocol_V1_EphemeralState) -> Void) -> AgentProtocol_V1_WrapperMessage {
            var state = AgentProtocol_V1_EphemeralState()
            state.busy = true
            change(&state)
            return .with { $0.state = state }
        }
        func bash(_ label: String) -> AgentProtocol_V1_ToolCall { .with { $0.id = "toolu_1"; $0.name = "Bash"; $0.label = label } }
        let steps: [(AgentProtocol_V1_WrapperMessage, String)] = [
            (state { $0.thinking = true }, "thinking"),
            (state { $0.responding = true }, "responding"),
            // Told again, unchanged: still responding.
            (state { $0.responding = true }, "responding"),
            (state { $0.tools = [bash("Bash")]; $0.activity = "Bash" }, "waiting tool:Bash"),
            // The call's row, with its input, before the state that labels
            // it: its line is made from it, as the host path makes it.
            (.with { $0.entries = .with { $0.entries = [.with {
                $0.id = "toolu_1"; $0.role = .assistant; $0.activities = ["Bash: ls"]
                $0.toolUse = .with { $0.id = "toolu_1"; $0.name = "Bash"; $0.inputJson = #"{"command":"ls"}"# }
            }] } }, "waiting tool:Bash"),
            (state { $0.tools = [bash("Bash: ls")]; $0.activity = "Bash: ls" }, "waiting tool:Bash: ls"),
            (state { _ in }, "thinking"),
            (state { $0.responding = true }, "responding"),
            (.with { $0.state = .init() }, "idle"),
        ]
        var seen: [String] = []
        for (message, expected) in steps {
            process.take(message)
            seen.append(await turn(of: record, becomes: expected))
        }
        #expect(seen == steps.map(\.1))
        #expect(record.info.turn == nil, "idle is none in the list")
    }

    /// Compacting its context (EphemeralState.compacting_since): said since
    /// when, in the list too, until it is over; and a turn that ends, or an
    /// agent whose connection comes back without it, says it no longer.
    @Test func aCompactionIsSaidWhileItGoesOn() async {
        let process = DrivenProcess()
        let record = server.takeDriven(SessionInfo(id: "driven-compact", agent: .claude, cwd: "/tmp", title: "Compact", created: 0),
                                       process: process)
        func state(busy: Bool = true, since: Int64) -> AgentProtocol_V1_WrapperMessage {
            .with { $0.state = .with { $0.busy = busy; $0.compactingSince = since } }
        }
        process.take(state(since: 0))
        #expect(await turn(of: record, becomes: "thinking") == "thinking")
        process.take(state(since: 90_500))
        #expect(await turn(of: record, becomes: "compacting since 90.5") == "compacting since 90.5")
        #expect(record.info.turn == TurnState(.thinking, compacting: 90.5), "the list has it")
        process.take(state(since: 0))
        #expect(await turn(of: record, becomes: "thinking") == "thinking")
        process.take(state(since: 95_000))
        #expect(await turn(of: record, becomes: "compacting since 95.0") == "compacting since 95.0")
        process.take(state(busy: false, since: 0))
        #expect(await turn(of: record, becomes: "idle") == "idle")
        #expect(record.compacting == nil)
    }

    /// A long silence (EphemeralState.quiet_since): said since when, in the
    /// list too, until the agent writes again or its turn ends.
    @Test func aLongSilenceIsSaidUntilItWrites() async {
        let process = DrivenProcess()
        let record = server.takeDriven(SessionInfo(id: "driven-quiet", agent: .claude, cwd: "/tmp", title: "Quiet", created: 0),
                                       process: process)
        func state(busy: Bool = true, since: Int64) -> AgentProtocol_V1_WrapperMessage {
            .with { $0.state = .with { $0.busy = busy; $0.quietSince = since } }
        }
        process.take(state(since: 0))
        #expect(await turn(of: record, becomes: "thinking") == "thinking")
        process.take(state(since: 90_500))
        #expect(await turn(of: record, becomes: "thinking quiet since 90.5") == "thinking quiet since 90.5")
        #expect(record.info.turn == TurnState(.thinking, quiet: 90.5), "the list has it")
        process.take(state(since: 0))
        #expect(await turn(of: record, becomes: "thinking") == "thinking")
        process.take(state(since: 95_000))
        #expect(await turn(of: record, becomes: "thinking quiet since 95.0") == "thinking quiet since 95.0")
        process.take(state(busy: false, since: 0))
        #expect(await turn(of: record, becomes: "idle") == "idle")
        #expect(record.quiet == nil)
    }

    /// A message sent to an idle agent as its connection drops, and lost
    /// with it: the session doesn't go on working for ever, and says once,
    /// when the agent has been idle a while, that it may not have it; what
    /// waited behind it goes over. And so while an older one is still listed.
    @Test func aMessageLostWithTheConnectionIsSaidOnce() async throws {
        let grace = VisorServer.untakenGrace
        VisorServer.untakenGrace = .milliseconds(100)
        defer { VisorServer.untakenGrace = grace }
        let process = DrivenProcess()
        let record = server.takeDriven(SessionInfo(id: "driven-lost", agent: .claude, cwd: "/tmp", title: "Lost", created: 0), process: process)
        var sent: [AgentProtocol_V1_DriverMessage] = []
        func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        func settled(_ done: () -> Bool) async {
            for _ in 0..<300 where !done() { await pause(10) }
        }
        func begin(_ message: AgentProtocol_V1_DriverMessage) {
            process.take(.with { $0.entries = .with { $0.entries = [.with { $0.id = message.send.id; $0.role = .user; $0.text = "as its log has it" }] } })
            process.take(.with { $0.state = .with { $0.busy = true } })
            process.take(.with { $0.state = .init() })
        }
        let first = process.attach { sent.append($0) }
        process.take(.with { $0.state = .init() })
        server.deliver("old", to: record)
        begin(try #require(sent.last))
        await settled { !record.info.busy }
        #expect(record.unwritten.map(\.text) == ["old"])

        // The wait for "old" runs; "x" goes down the line as it drops.
        await pause(50)
        server.deliver("x", to: record)
        #expect(record.info.busy)
        server.deliver("behind", to: record)
        #expect(record.info.queued == ["behind"])
        process.detach(first)
        _ = process.attach { sent.append($0) }
        process.take(.with { $0.state = .init() })
        await settled { sent.last?.send.text == "behind" }
        #expect(sent.map(\.send.text) == ["old", "x", "behind"], "what waited goes over")
        #expect(record.unwritten.contains { $0.text == "x" })
        begin(try #require(sent.last))
        await settled { record.unwritten.isEmpty }
        #expect(record.unwritten.isEmpty && !record.info.busy, "\(record.unwritten.map(\.text))")
        #expect(record.notice == "The connection to the agent dropped, and it may not have “x”: say it again if it doesn't answer.")

        // Said once.
        record.notice = nil
        server.deliver("next", to: record)
        begin(try #require(sent.last))
        await settled { record.unwritten.isEmpty }
        #expect(record.unwritten.isEmpty && record.notice == nil, "\(record.notice ?? "")")
    }
}
}

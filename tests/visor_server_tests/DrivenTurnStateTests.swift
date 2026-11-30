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
}
}

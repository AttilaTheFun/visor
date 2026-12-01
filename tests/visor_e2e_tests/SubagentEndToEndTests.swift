// A subagent, end to end on both paths (fixtures/subagent_turn.jsonl: a
// turn that sends one off with the Agent tool, its files beside the
// conversation's as Claude Code keeps them): the session lists it (its
// row and capsule), finished once its conversation ends with its answer,
// and its conversation is readable; under agent-wrapper as on the host,
// from the conversation the wrapper said (a dial-in's files are this
// computer's).

import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    /// `session`'s subagents once one is listed and finished.
    func finishedSubagents(_ session: String) async -> [SubagentInfo]? {
        await eventually(15) { () -> [SubagentInfo]? in
            guard let listed = server.session(session)?.info.subagents, listed.contains(where: { !$0.running }) else { return nil }
            return listed
        }
    }

    @Test func aSubagentIsListedAndReadableTheSameOnBothPaths() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        setenv("FAKE_CLAUDE_RECORDING", try Self.runfile("SUBAGENT_RECORDING"), 1)
        defer {
            unsetenv("VISOR_AGENT_WRAPPER")
            setenv("FAKE_CLAUDE_RECORDING", (try? Self.runfile("RECORDING")) ?? "", 1)
        }
        try await start()

        server.settings.nativeAgentsDialIn = false
        let hosted = UUID().uuidString.lowercased()
        client.send(.start(id: hosted, agent: .claude, cwd: "~", title: "Subagent on the host", skipPermissions: true))
        let hostRecord = try #require(await eventually { server.session(hosted) }, "the host session started")
        client.send(.subscribe(session: hosted))
        _ = try await turn(hosted, says: "count them", turn: 1)
        let onHost = try #require(await finishedSubagents(hosted), "the host path lists its subagent\n\(said)")
        #expect(!hostRecord.driven)

        server.settings.nativeAgentsDialIn = true
        let wrapped = UUID().uuidString.lowercased()
        client.send(.start(id: wrapped, agent: .claude, cwd: "~", title: "Subagent under the wrapper", skipPermissions: true))
        let record = try #require(await eventually { server.session(wrapped) }, "the wrapped session started")
        client.send(.subscribe(session: wrapped))
        _ = try await turn(wrapped, says: "count them", turn: 1)
        #expect(server.isDialIn(record), "under the wrapper\n\(said)")
        let underWrapper = try #require(await finishedSubagents(wrapped), "the wrapper's session lists its subagent\n\(said)")

        #expect(underWrapper.map(\.id) == ["sub1"] && underWrapper.first?.description == "Count the files", "\(underWrapper)")
        #expect(underWrapper.first?.type == "general-purpose" && underWrapper.first?.call == "toolu_sub1")
        #expect(underWrapper == onHost, "the same as the host path's: \(onHost)")
        let rows = server.subagentTranscript(of: record, agent: "sub1")
        #expect(rows.contains { $0.text == "There are 3 files." }, "its conversation, readable: \(rows.map(\.text))")
        #expect(rows.map(\.text) == server.subagentTranscript(of: hostRecord, agent: "sub1").map(\.text))
        server.stopAgent(record)
    }
}

// A question on the side (`/btw`), end to end on both paths: answered from
// the conversation without a turn of the session's, the questions asked
// before it and their answers going with it. Under agent-wrapper it goes
// down as DriverMessage.side_question (agent_protocol 0.14.0) and its
// answer comes back as side_answer; fake-claude answers as Claude Code
// does ("On the side: <question> (after <n>)").

import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    /// `/btw <question>` in `session`: its answer once it has come.
    func sideAnswer(_ session: String, asks question: String) async throws -> String {
        client.send(.send(session: session, text: "/btw " + question))
        let answer = await eventually {
            server.session(session)?.info.side.first { $0.question == question && ($0.answer != nil || $0.failure != nil) }
        }
        let side = try #require(answer, "the side question \"\(question)\" answered\n\(said)")
        return try #require(side.answer, "answered, not failed: \(side.failure ?? "")\n\(said)")
    }

    @Test func aSideQuestionIsAnsweredTheSameOnBothPaths() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        try await start()

        server.settings.nativeAgentsDialIn = false
        let hosted = UUID().uuidString.lowercased()
        client.send(.start(id: hosted, agent: .claude, cwd: "~", title: "Side on the host", skipPermissions: true))
        let hostRecord = try #require(await eventually { server.session(hosted) }, "the host session started")
        client.send(.subscribe(session: hosted))
        _ = try await turn(hosted, says: "first", turn: 1)
        let host = [try await sideAnswer(hosted, asks: "what's left?"), try await sideAnswer(hosted, asks: "and then?")]
        #expect(!hostRecord.driven)

        server.settings.nativeAgentsDialIn = true
        let wrapped = UUID().uuidString.lowercased()
        client.send(.start(id: wrapped, agent: .claude, cwd: "~", title: "Side under the wrapper", skipPermissions: true))
        let record = try #require(await eventually { server.session(wrapped) }, "the wrapped session started")
        client.send(.subscribe(session: wrapped))
        _ = try await turn(wrapped, says: "first", turn: 1)
        #expect(record.driven, "under the wrapper\n\(said)")
        let driven = [try await sideAnswer(wrapped, asks: "what's left?"), try await sideAnswer(wrapped, asks: "and then?")]

        #expect(driven == ["On the side: what's left? (after 0)", "On the side: and then? (after 1)"], "\(driven)")
        #expect(driven == host, "the same as the host path's: \(host)")
        // No turn of the session's: the next is its turn 2.
        _ = try await turn(wrapped, says: "second", turn: 2)
        server.stopAgent(record)
    }
}

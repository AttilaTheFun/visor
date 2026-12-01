// Claude Code signed out, end to end, as Claude Code 2.1.333 says it
// (fixtures/signed_out.jsonl, recorded with no credentials):
//
// - a turn on the host path and one under the real agent-wrapper fail the
//   same way: the client is told "Not logged in · Please run /login" as the
//   turn's failure (on the wrapper path, agent_protocol 0.11.0's
//   WrapperMessage.failure), and the words are a row on both;
// - `/login` in the wrapped session signs Claude in again beside it:
//   fake-claude's `auth login` shows its page, which the client is told
//   (the session's `signIn`), takes the code sent back (`signIn`), and is
//   signed in; the wrapper is started again on the new sign-in, and the
//   next turn is answered, the conversation carried on.

import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    static let signedOutWords = "Not logged in · Please run /login"

    /// Sends `text` to `session`, whose Claude is signed out: the turn's
    /// failure, once it is told and the turn has ended.
    func signedOutTurn(_ session: String, says text: String) async throws -> [String] {
        let before = client.failures[session]?.count ?? 0
        let turnsBefore = client.turns[session]?.count ?? 0
        client.send(.send(session: session, text: text))
        let failed = await eventually {
            let failures = Array((client.failures[session] ?? []).dropFirst(before))
            let idle = (client.turns[session] ?? []).dropFirst(turnsBefore).last == "idle"
            return !failures.isEmpty && idle ? failures : nil
        }
        return try #require(failed, "the turn's failure told, and the turn ended\n\(said)")
    }

    @Test func aSignedOutTurnFailsTheSameWayOnBothPathsAndLoginSignsTheWrapperIn() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        setenv("FAKE_CLAUDE_SIGNED_OUT_RECORDING", try Self.runfile("SIGNED_OUT_RECORDING"), 1)
        defer {
            unsetenv("VISOR_AGENT_WRAPPER")
            unsetenv("FAKE_CLAUDE_SIGNED_OUT_RECORDING")
        }
        try await start()

        // 1. The host path, signed out.
        server.settings.nativeAgentsDialIn = false
        let hosted = UUID().uuidString.lowercased()
        client.send(.start(id: hosted, agent: .claude, cwd: "~", title: "Signed out on the host", skipPermissions: true))
        let hostRecord = try #require(await eventually { server.session(hosted) }, "the host session started")
        client.send(.subscribe(session: hosted))
        let onHost = try await signedOutTurn(hosted, says: "hi")
        #expect(!hostRecord.driven)
        #expect(onHost == [Self.signedOutWords], "the host path's failure: \(onHost)")
        // Its row comes from Claude's file, read a moment after the
        // failure on stdout.
        let hostRow = await eventually { client.replies(hosted, containing: Self.signedOutWords).isEmpty ? nil : true }
        #expect(hostRow == true, "its words a row\n\(said)")

        // 2. Under the wrapper, signed out: the same.
        server.settings.nativeAgentsDialIn = true
        let wrapped = UUID().uuidString.lowercased()
        client.send(.start(id: wrapped, agent: .claude, cwd: "~", title: "Signed out under the wrapper", skipPermissions: true))
        let record = try #require(await eventually { server.session(wrapped) }, "the wrapped session started")
        client.send(.subscribe(session: wrapped))
        let underWrapper = try await signedOutTurn(wrapped, says: "hi")
        #expect(record.driven, "driven: under the wrapper")
        #expect(underWrapper == onHost, "the same failure both ways: \(underWrapper)\n\(said)")
        let wrappedRow = await eventually { client.replies(wrapped, containing: Self.signedOutWords).isEmpty ? nil : true }
        #expect(wrappedRow == true, "its words a row\n\(said)")
        let first = try #require(await dialledIn(wrapped), "the wrapper dialled in\n\(said)")

        // 3. `/login`: the page, the code, signed in, the wrapper again.
        client.send(.send(session: wrapped, text: "/login"))
        let page = await eventually { client.signIns[wrapped] ?? nil }
        #expect(page == "https://claude.ai/oauth/authorize?fake-claude=1", "the sign-in's page told: \(page ?? "none")\n\(said)")
        client.send(.signIn(session: wrapped, code: "fake-code#state"))
        let signedIn = await eventually { record.notice?.contains("Signed in to Claude again") == true ? true : nil }
        #expect(signedIn == true, "signed in: \(record.notice ?? "no notice")\n\(said)")
        let cleared = await eventually { client.signIns[wrapped] == .some(nil) ? true : nil }
        #expect(cleared == true, "no sign-in waits once it ended")
        var again: (agent: String, pid: Int32)?
        for _ in 0..<60 where again == nil {
            if let now = await dialledIn(wrapped, seconds: 1), now.pid != first.pid { again = now }
        }
        let restarted = try #require(again, "a new wrapper dialled in, on the new sign-in\n\(said)")

        // 4. The next turn is answered: turn 2 of the conversation.
        _ = try await turn(wrapped, says: "after signing in", turn: 2)
        #expect(client.failures[wrapped]?.count == 1, "no failure since: \(client.failures[wrapped] ?? [])")

        server.stopAgent(record)
        #expect(await gone(restarted.pid), "Stop Agent ended the wrapper")
    }
}

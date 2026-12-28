// A model change in a native session under agent-wrapper, taken live
// (agent_protocol 0.12.0's protocol 3, DriverMessage.model): the same
// wrapper and harness carry on, with no restart.
//
// - Claude: its model changed between turns is sent as Claude Code's
//   `set_model` (fake-claude logs it, and its next init says the model);
//   one it refuses is told with why, and asked for again when chosen again;
//   its effort, a launch option, still restarts it
//   (aSessionsEffortReachesClaudeOnBothPathsAndAChangeRestartsIt).
// - Codex: its model and effort go with its next `turn/start`.

import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    @Test func aClaudeModelChangeUnderTheWrapperIsTakenWithNoRestart() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        try await start()
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Model switch", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))
        _ = try await turn(session, says: "first", turn: 1)
        let wrapper = try #require(await dialledIn(session), "under the wrapper\n\(said)")
        #expect((record.process as? DrivenProcess)?.takesModelLive == true, "its wrapper said protocol 3")

        client.send(.settings(session: session, model: "claude-sonnet-5-5", effort: nil))
        let set = await eventually { (try? String(contentsOf: fakeLog, encoding: .utf8))?.contains("model set to claude-sonnet-5-5") == true ? true : nil }
        #expect(set == true, "Claude was sent set_model\n\(said)")
        #expect(record.info.model == "claude-sonnet-5-5")
        #expect(record.move?.model == "claude-sonnet-5-5", "a later agent starts on it too")

        _ = try await turn(session, says: "second", turn: 2)
        #expect(record.info.modelAsked == nil && record.info.modelRefused == nil, "it has it")

        // One Claude refuses: told, with why; chosen again, asked for again.
        let refusals = { ((try? String(contentsOf: self.fakeLog, encoding: .utf8)) ?? "").components(separatedBy: "model refused-model refused").count - 1 }
        for time in 1...2 {
            client.send(.settings(session: session, model: "refused-model", effort: nil))
            let told = await eventually { refusals() == time && record.info.modelRefused == "no access to refused-model" ? true : nil }
            #expect(told == true, "refused, time \(time)\n\(said)")
            #expect(record.info.model == "refused-model" && record.info.reportedModel == "claude-sonnet-5-5", "chosen, and what it runs on, apart")
        }
        client.send(.settings(session: session, model: "claude-sonnet-5-5", effort: nil))
        let back = await eventually { record.info.modelRefused == nil && record.info.modelAsked == nil ? true : nil }
        #expect(back == true, "the one it has, chosen again")
        _ = try await turn(session, says: "third", turn: 3)

        let still = try #require(await dialledIn(session), "still dialled in\n\(said)")
        #expect(still.pid == wrapper.pid && still.agent == wrapper.agent, "the same wrapper: no restart")
        server.stopAgent(record)
        #expect(await gone(wrapper.pid), "Stop Agent ended the wrapper")
    }

    @Test func aCodexModelAndEffortChangeUnderTheWrapperGoesWithItsNextTurn() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        let codexLog = root.appendingPathComponent("fake-codex.log").path
        let script = root.appendingPathComponent("bin/codex")
        let body = "#!/bin/sh\nexec '\(try Self.runfile("FAKE_CODEX"))' \"$@\" '\(try Self.runfile("CODEX_RECORDING"))' '\(codexLog)'\n"
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try await start()
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .codex, cwd: "~", title: "Codex model switch", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))
        let codexSaid = { (try? String(contentsOfFile: codexLog, encoding: .utf8)) ?? "" }
        let turnStarts = { () -> [[String: Any]] in
            codexSaid().split(separator: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
                .filter { $0["method"] as? String == "turn/start" }.compactMap { $0["params"] as? [String: Any] }
        }
        let idles = { (self.client.turns[session] ?? []).filter { $0 == "idle" }.count }

        client.send(.send(session: session, text: "first"))
        let wrapper = try #require(await dialledIn(session), "under the wrapper\n\(said)\nfake-codex:\n\(codexSaid())")
        let first = await eventually { idles() >= 1 && turnStarts().count == 1 ? true : nil }
        try #require(first == true, "the first turn\n\(said)\nfake-codex:\n\(codexSaid())")

        client.send(.settings(session: session, model: "gpt-next", effort: "low"))
        let set = await eventually { record.move?.model == "gpt-next" ? true : nil }
        #expect(set == true)
        try await Task.sleep(for: .milliseconds(300))
        client.send(.send(session: session, text: "second"))
        let second = await eventually { turnStarts().count == 2 && idles() >= 2 ? true : nil }
        try #require(second == true, "the second turn\n\(said)\nfake-codex:\n\(codexSaid())")
        let params = turnStarts().last ?? [:]
        #expect(params["model"] as? String == "gpt-next", "its next turn's model: \(params)")
        #expect(params["effort"] as? String == "low", "its next turn's effort: \(params)")
        let still = try #require(await dialledIn(session), "still dialled in\n\(said)")
        #expect(still.pid == wrapper.pid, "the same wrapper: no restart")
        let threads = codexSaid().split(separator: "\n").filter { $0.contains("\"thread/start\"") || $0.contains("\"thread/resume\"") }
        #expect(threads.count == 1, "the same thread: \(threads.count)")
        server.stopAgent(record)
        #expect(await gone(wrapper.pid), "Stop Agent ended the wrapper")
    }
}

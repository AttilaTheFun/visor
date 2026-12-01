// What a Claude session spends, and its account's plan and limits, end to
// end on both paths (fixtures/usage_turn.jsonl: a subscription's turn that
// says its windows and, at its result, the running total and cost): under
// agent-wrapper (agent_protocol 0.13.0's EphemeralState.spent, plan,
// limits, background) the session's usage, what it runs in the background,
// and the account's plan and limits are what the host path gives.

import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    @Test func aSessionsSpendingAndItsAccountsLimitsAreTheSameOnBothPaths() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        setenv("FAKE_CLAUDE_RECORDING", try Self.runfile("USAGE_RECORDING"), 1)
        defer {
            unsetenv("VISOR_AGENT_WRAPPER")
            setenv("FAKE_CLAUDE_RECORDING", (try? Self.runfile("RECORDING")) ?? "", 1)
        }
        try await start()

        // The host path.
        server.settings.nativeAgentsDialIn = false
        let hosted = UUID().uuidString.lowercased()
        client.send(.start(id: hosted, agent: .claude, cwd: "~", title: "Usage on the host", skipPermissions: true))
        let hostRecord = try #require(await eventually { server.session(hosted) }, "the host session started")
        client.send(.subscribe(session: hosted))
        _ = try await turn(hosted, says: "one", turn: 1)
        let hostUsage = await eventually { hostRecord.info.usage }
        #expect(!hostRecord.driven)
        let hostAccount = server.account(for: .claude)

        // Under the wrapper: a session of its own, the same turn.
        server.settings.nativeAgentsDialIn = true
        let wrapped = UUID().uuidString.lowercased()
        client.send(.start(id: wrapped, agent: .claude, cwd: "~", title: "Usage under the wrapper", skipPermissions: true))
        let record = try #require(await eventually { server.session(wrapped) }, "the wrapped session started")
        client.send(.subscribe(session: wrapped))
        _ = try await turn(wrapped, says: "one", turn: 1)
        #expect(record.driven, "under the wrapper\n\(said)")
        let usage = await eventually { record.info.usage }

        let expected = SessionUsage(input: 12 + 4000, cached: 4000, output: 40, cost: 0.125)
        #expect(hostUsage == expected, "the host path's: \(String(describing: hostUsage))")
        #expect(usage == expected, "the wrapper's, the same: \(String(describing: usage))\n\(said)")
        let account = server.account(for: .claude)
        #expect(account?.plan == "Subscription" && account?.subscription == true, "\(String(describing: account))")
        #expect(account?.limits.map(\.name) == ["5-hour", "Weekly"])
        #expect(account?.limits.first?.used == 0.17 && account?.limits.first?.resets == 1796010000)
        #expect(account?.plan == hostAccount?.plan && account?.limits == hostAccount?.limits, "the same as the host path said")

        // What runs in the background (agent_protocol's
        // EphemeralState.background): the command, waited on after the
        // turn's result until it ended, the same both ways; then nothing.
        let waited = "waiting background:npm run watch"
        #expect(client.turns[hosted]?.contains(waited) == true, "the host path's: \(client.turns[hosted] ?? [])")
        #expect(client.turns[wrapped]?.contains(waited) == true, "the wrapper's, the same: \(client.turns[wrapped] ?? [])\n\(said)")
        #expect(hostRecord.info.background.isEmpty && record.info.background.isEmpty, "nothing once it ended")

        // A second turn whose result says the same running total (the
        // fixture's is fixed): nothing more spent, counted once.
        _ = try await turn(wrapped, says: "two", turn: 2)
        try await Task.sleep(for: .milliseconds(300))
        #expect(record.info.usage == expected, "a total said again adds nothing: \(String(describing: record.info.usage))")
        server.stopAgent(record)
    }
}

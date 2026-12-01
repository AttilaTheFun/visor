// The memory guard for a native session under agent-wrapper (agent_protocol
// 0.15.0), end to end: its wrapper weighs its agent and what it runs, the
// session is told how much they hold, as the host's agents' are; a new
// limit goes down to the running wrapper (DriverMessage.memory_limit), and
// past it the wrapper stops the process holding the most (here the agent
// itself, fake-claude) and the session is told which and why.

import Foundation
@testable import VisorAgent
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    @Test func aDialInSessionsMemoryIsWeighedAndItsLimitGuarded() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        let limit = AgentChildren.memoryLimit
        defer {
            unsetenv("VISOR_AGENT_WRAPPER")
            AgentChildren.memoryLimit = limit
        }
        try await start()
        server.settings.nativeAgentsDialIn = true
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Memory", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))
        _ = try await turn(session, says: "first", turn: 1)
        let wrapper = try #require(await dialledIn(session), "under the wrapper\n\(said)")
        #expect((record.process as? DrivenProcess)?.wrapperProtocol ?? 0 >= 5, "its wrapper takes a memory limit")

        // Weighed, as the host's agents are (every five seconds).
        let weighed = await eventually(15) { record.info.memory.flatMap { $0 > 0 ? $0 : nil } }
        #expect(weighed != nil, "the agent's memory told\n\(said)")

        // A limit under what it holds: the agent itself stopped, and why.
        server.setAgentMemoryLimit(1 << 20)
        let told = await eventually(20) { record.notice.flatMap { $0.contains("Visor stopped") ? $0 : nil } }
        #expect(told?.hasPrefix("Visor stopped the agent itself") == true, "\(told ?? "no notice")\n\(said)")
        #expect(told?.contains("over the session's limit") == true)
        server.stopAgent(record)
        #expect(await gone(wrapper.pid), "Stop Agent ended the wrapper")
    }
}

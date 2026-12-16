// A native session under agent-wrapper (a dial-in's) is offered for a move
// to another computer once it has turns: its conversation is the one its
// wrapper said, read from where Claude Code keeps it here. Its process
// (the driver's) knows no conversation of its own, so a check of that alone
// refused every native session ("no conversation to move yet").

import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    @Test func aDialInSessionWithTurnsIsOfferedForAMove() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        try await start()
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Move me", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))
        _ = try await turn(session, says: "first", turn: 1)
        _ = try await turn(session, says: "second", turn: 2)
        #expect(server.isDialIn(record), "under the wrapper\n\(said)")
        let conversation = try #require(record.move?.conversation.isEmpty == false ? record.move?.conversation : nil,
                                        "the conversation its wrapper said\n\(said)")

        var ask = Envelope(type: "migration")
        ask.session = session
        let offered = await server.migrationOffer(ask)
        let offer = try #require(offered.offer, "offered: \(offered.message ?? "no message")\n\(said)")
        #expect(offer.resumeID == conversation)
        let carried = try #require(server.migrationsOut[offer.token]?.files["conversation-0"], "its conversation's file")
        let text = try String(contentsOf: carried, encoding: .utf8)
        #expect(text.contains("Replied to turn 1: first") && text.contains("Replied to turn 2: second"),
                "both turns carried: \(carried.path)")
    }
}

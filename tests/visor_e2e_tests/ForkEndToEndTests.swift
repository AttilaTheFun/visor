// Forking and branching a native session under agent-wrapper (a dial-in),
// end to end: `/fork <prompt>` and `/branch [name]` make sessions of their
// own from the conversation its wrapper said (this computer's, as the
// host's agent keeps it). Each carries that conversation on, on a copy of
// its own (`--fork-session`), made by its own wrapper from its first agent
// (agent-wrapper 0.16's fork_session): never on the old host path. The
// parent's own conversation goes on untouched.

import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    /// The session made from `parent` with `origin`, once it is there.
    func child(of parent: String, origin: SessionOrigin) async -> SessionRecord? {
        await eventually { server.sessions.first { $0.info.parent == parent && $0.info.origin == origin } }
    }

    @Test func aDialInSessionForksAndBranchesFromItsWrappersConversation() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        try await start()
        server.settings.nativeAgentsDialIn = true
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Forked", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))
        _ = try await turn(session, says: "first", turn: 1)
        #expect(server.isDialIn(record), "under the wrapper\n\(said)")
        let conversation = try #require(record.move.flatMap { $0.conversation.isEmpty ? nil : $0.conversation }, "its wrapper's conversation")

        // /fork: a session of its own, its prompt the turn after the first.
        client.send(.send(session: session, text: "/fork on the fork"))
        let fork = try #require(await child(of: session, origin: .fork), "the fork made\n\(said)")
        client.send(.subscribe(session: fork.info.id))
        let forkReply = await eventually { client.replies(fork.info.id, containing: "Replied to turn 2: on the fork").first }
        #expect(forkReply != nil, "the fork carried the conversation on: its turn 2\n\(said)")
        let forked = await eventually { server.localConversation(of: fork).flatMap { $0 != conversation ? $0 : nil } }
        #expect(forked != nil, "on a copy of its own, not the parent's \(conversation)")
        #expect(server.isDialIn(fork) && fork.pendingFork == nil, "its first agent under the wrapper, which made the copy")

        // /branch: a session that waits for its first words.
        client.send(.send(session: session, text: "/branch side"))
        let branch = try #require(await child(of: session, origin: .branch), "the branch made\n\(said)")
        #expect(branch.info.title == "side")
        client.send(.subscribe(session: branch.info.id))
        _ = try await turn(branch.info.id, says: "on the branch", turn: 2)
        #expect(server.isDialIn(branch) && branch.pendingFork == nil, "the branch's first agent under the wrapper too")

        // The parent goes on from its own conversation, untouched by both.
        _ = try await turn(session, says: "second", turn: 2)
        #expect(record.move?.conversation == conversation, "the parent's conversation, still its own")
        server.stopAgent(record)
    }
}

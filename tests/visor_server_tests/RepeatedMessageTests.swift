// What the user sends is no row until the agent's log writes it:
// the server remembers the words as sent, and the same words sent again
// are a new message, not the one already written.

@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Foundation
import Testing

extension ServerTests {
@Suite @MainActor final class RepeatedMessageTests {
    init() { TestPlatform.install() }

    @Test func testSentWordsWaitForTheLog() {
        let info = SessionInfo(id: "s", agent: .claude, cwd: "/tmp", title: "t", created: 0)
        let r = SessionRecord(info: info, process: IdleProcess(agent: .claude, cwd: "/tmp", skipPermissions: true, resume: nil))
        let first = TranscriptEntry(id: "user-file-a", role: .user, text: "go on")
        let reply = TranscriptEntry(id: "msg_1", role: .assistant, text: "Done.")
        r.replaceEntriesForTesting([first, reply])

        // Sent: no row, remembered.
        r.appendUser("go on")
        #expect(r.entries.map(\.id) == ["user-file-a", "msg_1"])
        #expect(r.unwritten.count == 1)

        // The log still has only the first "go on": this one waits.
        r.settle(in: [first, reply])
        #expect(r.unwritten.count == 1)

        // The log writes it: remembered no more.
        r.settle(in: [first, reply, TranscriptEntry(id: "user-file-b", role: .user, text: "go on")])
        #expect(r.unwritten.isEmpty)
    }

    @Test func testEveryAgentWaitsForItsLog() {
        let info = SessionInfo(id: "c", agent: .codex, cwd: "/tmp", title: "t", created: 0)
        let r = SessionRecord(info: info, process: CodexAppServerProcess(cwd: "/tmp", skipPermissions: true, resume: nil))
        r.appendUser("Build it")
        #expect(r.entries.isEmpty)
        #expect(r.unwritten.map(\.text) == ["Build it"])
    }
}
}

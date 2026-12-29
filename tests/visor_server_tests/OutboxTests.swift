// The outbox: what is said while the agent works waits on the server with
// the files it came with, and is written down with the session, so neither
// a busy agent nor a restart of the app loses a message or its attachments.

import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class OutboxTests {
    init() { TestPlatform.install() }

    private func record() -> SessionRecord {
        let info = SessionInfo(id: "s", agent: .claude, cwd: "/tmp", title: "t", created: 0)
        return SessionRecord(info: info, process: IdleProcess(agent: .claude, cwd: "/tmp", skipPermissions: true, resume: nil))
    }

    /// What an agent ended without beginning waits again as it was said,
    /// with its files and where it came from, ahead of what came after;
    /// it isn't told as lost.
    @Test func whatWasNeverBegunIsPutBackInFront() {
        let r = record()
        for (forAgent, text, images, origin) in [("Look\n\nAttached image:\n- /in/a.png", "Look", ["/files/a.png"], TurnOrigin.user),
                                                 ("a wake-up", "a wake-up", [], .system)] {
            r.appendUser(text, images: images, origin: origin)
            r.noteHanded(forAgent, text: text, images: images, origin: origin)
        }
        r.enqueue("said since")
        #expect(r.putBack(["Look\n\nAttached image:\n- /in/a.png", "a wake-up", "never sent"]) == 2)
        #expect(r.info.queued == ["Look", "a wake-up", "said since"])
        #expect(r.queuedImages == [["/files/a.png"], [], []])
        #expect(r.queuedOrigins == [.user, .system, .user])
        #expect(r.unwritten.isEmpty)
        #expect(r.putBack(["a wake-up"]) == 0, "once")
    }

    @Test func testQueuedMessagesKeepTheirFiles() {
        let r = record()
        r.enqueue("Look at this", images: ["/files/a.png"])
        r.enqueue("", images: ["/files/clip.mov"])
        r.enqueue("And this", images: [])
        // Clients see the words.
        #expect(r.info.queued == ["Look at this", "", "And this"])

        // Dropping one drops its files.
        r.unqueue("And this")
        #expect(r.queuedImages == ([["/files/a.png"], ["/files/clip.mov"]]))

        // Taken a message at a time, each with its own files.
        let first = r.takeNextQueued()
        #expect((first?.text) == "Look at this")
        #expect((first?.images) == ["/files/a.png"])
        let second = r.takeNextQueued()
        #expect((second?.text) == "")
        #expect((second?.images) == ["/files/clip.mov"])
        #expect(r.takeNextQueued() == nil)
        #expect(r.info.queued.isEmpty)
        #expect(r.queuedImages.isEmpty)
    }

    @Test func testTheOutboxIsWrittenDownWithTheSession() throws {
        let r = record()
        r.enqueue("Look at this", images: ["/files/a.png"])
        let data = try JSONEncoder().encode(r.stored)
        let back = try JSONDecoder().decode(StoredSession.self, from: data)
        #expect(back.info.queued == ["Look at this"])
        #expect(back.queuedImages == ([["/files/a.png"]]))

        // A file from before the outbox was kept reads as words alone.
        var old = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        old.removeValue(forKey: "queuedImages")
        let older = try JSONDecoder().decode(StoredSession.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(older.queuedImages == nil)
        #expect(older.info.queued == ["Look at this"])
    }

    /// A message handed over from the queue is in neither the queue nor the
    /// thread until the agent's log has it (Codex compacting its context
    /// first, for minutes): the session says it was delivered meanwhile,
    /// while the agent works, never an agent's own command.
    @Test func testWhatTheAgentHasNotWrittenDownIsSaidDelivered() {
        let r = record()
        _ = r.apply(.busy(true))
        r.appendUser("remove the label")
        r.appendUser("/goal ship it")
        #expect(r.info.delivered == ["remove the label"])
        // Written to the log: no longer on its way.
        _ = r.take(fileRow: TranscriptEntry(id: "user-file-1", role: .user, text: "remove the label"))
        #expect(r.info.delivered == [])
        // The turn over: nothing is on its way, whatever was not written.
        r.appendUser("and the case")
        #expect(r.info.delivered == ["and the case"])
        _ = r.apply(.busy(false))
        #expect(r.info.delivered == [])
        // Neither kept on disk nor read back from it.
        _ = r.apply(.busy(true))
        #expect(r.info.delivered == ["and the case"])
        let reloaded = SessionRecord(info: r.info, process: IdleProcess(agent: .claude, cwd: "/tmp", skipPermissions: true, resume: nil))
        #expect(reloaded.info.delivered == [])
    }

    /// Words handed to an agent that went before its log had them (it
    /// exited as it started) were never taken: not said delivered under a
    /// later turn, and let go of once the log has had its time.
    @Test func testWhatAGoneAgentNeverWroteIsNotSaidDeliveredAgain() {
        let r = record()
        _ = r.apply(.busy(true))
        r.appendUser("what is the current status?")
        #expect(r.agentWent())
        #expect(r.info.delivered == [], "no longer on its way")
        #expect(!r.agentWent(), "nothing more went")
        _ = r.apply(.busy(false))
        // The next agent's turn shows only what it was handed.
        _ = r.apply(.busy(true))
        r.appendUser("hello")
        #expect(r.info.delivered == ["hello"])
        #expect((r.dropUntaken(after: .seconds(60))) == [], "the log has its time first")
        #expect(r.dropUntaken(after: .zero) == ["what is the current status?"])
        #expect(r.info.delivered == ["hello"])
    }

    /// Written by the log after its agent went (the log a moment behind):
    /// taken after all, so nothing is said of it.
    @Test func testWhatTheLogWritesLateWasTaken() {
        let r = record()
        _ = r.apply(.busy(true))
        r.appendUser("remove the label")
        r.agentWent()
        _ = r.take(fileRow: TranscriptEntry(id: "user-file-1", role: .user, text: "remove the label"))
        #expect(r.dropUntaken(after: .zero) == [])
    }

    /// Words the agent has, their row in the log not recognised (the thread
    /// read again under them, so their count is off): let go of, and only
    /// those. What was handed over since, and a command, stay.
    @Test func testWhatTheAgentHasIsLetGoOfThoughItsRowWasntRecognised() {
        let r = record()
        _ = r.take(fileRow: TranscriptEntry(id: "user-1", role: .user, text: "continue"))
        _ = r.apply(.busy(true))
        r.appendUser("continue")
        r.unwritten[0].seen = 5
        r.appendUser("/goal ship it")
        _ = r.take(fileRow: TranscriptEntry(id: "user-2", role: .user, text: "continue"))
        #expect(r.info.delivered == ["continue"], "still said to be on its way: the fault")
        let ended = ContinuousClock.now
        r.appendUser("and then")
        #expect(r.letGoOfTaken(handedBefore: ended, lost: []).untold == [])
        #expect(r.info.delivered == ["and then"])
        #expect(r.unwritten.map(\.text) == ["/goal ship it", "and then"])
    }

    /// Words lost with a dropped connection, for all anyone knows: said,
    /// unless the log has them after all, in a row after they were sent.
    @Test func testWhatADroppedConnectionLostIsSaidUnlessTheLogHasIt() {
        let r = record()
        _ = r.take(fileRow: TranscriptEntry(id: "user-1", role: .user, text: "continue"))
        _ = r.apply(.busy(true))
        for text in ["continue", "ship it"] { r.appendUser(text) }
        r.unwritten[1].seen = 5
        _ = r.take(fileRow: TranscriptEntry(id: "user-2", role: .user, text: "ship it"))
        #expect(r.unwritten.count == 2)
        #expect(r.letGoOfTaken(handedBefore: .now, lost: ["continue", "ship it"]).untold == ["continue"])
        #expect(r.unwritten.isEmpty)
    }

    /// Lost words are kept in mind until their own turn is let go of, and
    /// known by what the agent was sent (the pictures' paths under them).
    @Test func testWhatWasLostIsKeptUntilItsTurnIsLetGoOf() {
        let r = record()
        _ = r.apply(.busy(true))
        r.appendUser("old")
        let ended = ContinuousClock.now
        r.appendUser("look")
        r.noteHanded("look\n\nAttached image:\n- /a.png", text: "look", images: ["/a.png"], origin: .user)
        let sent = "look\n\nAttached image:\n- /a.png"
        var gone = r.letGoOfTaken(handedBefore: ended, lost: [sent, "written since"])
        #expect(gone.untold == [] && gone.stillLost == [sent])
        #expect(r.unwritten.map(\.text) == ["look"])
        gone = r.letGoOfTaken(handedBefore: .now, lost: gone.stillLost)
        #expect(gone.untold == ["look"] && gone.stillLost == [])
    }

    /// The server, told the agent went (its memory gone), names what it
    /// never took once the log has had its time, for the user to say again;
    /// a command its log may never write is let go of quietly.
    @Test func testTheSessionSaysWhatTheAgentNeverTook() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-outbox-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        let grace = VisorServer.untakenGrace
        VisorServer.untakenGrace = .milliseconds(50)
        defer { VisorServer.untakenGrace = grace }
        let server = VisorServer(port: 7972)
        defer { server.stop() }
        let r = record()
        server.sessions = [r]
        _ = r.apply(.busy(true))
        r.appendUser("what is the current status?")
        r.appendUser("/goal ship it")
        server.handle(.memory(nil), from: r)
        server.handle(.busy(false), from: r)
        for _ in 0..<40 where r.notice == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(r.notice == "The agent ended before it took “what is the current status?”: say it again.")
        #expect(r.unwritten.isEmpty)
    }
}
}

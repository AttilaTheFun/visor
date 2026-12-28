// Earlier rows a page at a time: from this device's cache while it has
// them, from the server past that, the server's page kept on the device
// and shown a page at a time too. A page asked for twice is asked for once.

import MessageCache
@testable import VisorClient
import VisorProtocol
import VisorServices
import XCTest

@MainActor
final class EarlierPagesTests: XCTestCase {
    private var server: ScriptedServer!
    private var host: AgentServerConnection!
    private var key: String { host.record.id + "/S" }

    override func setUp() async throws {
        try await super.setUp()
        AgentServerConnection.cache = .inMemory()
        server = ScriptedServer()
        ScriptedProvider.server = server
        AgentServerProviders.register(ScriptedProvider())
        VisorHost.settings = MemorySettings()
        host = AgentServerConnection(record: AgentServerRecord(name: "", address: "mac.example", provider: "scripted"))
        host.connect()
        await settle()
    }

    /// Until the main actor and the cache's queue have both done what
    /// was asked of them: a page read is asked for from a task, and its
    /// answer comes back to the main actor.
    private func settle() async {
        for _ in 0..<5 {
            for _ in 0..<20 { await Task.yield() }
            await AgentServerConnection.cacheQueue.drain()
        }
    }

    /// Settles until `done`, for as long as a slow machine takes (two
    /// seconds at most): the queue is another thread. Then until the cache
    /// has all it was given: rows are shown before they are written.
    private func settle(until done: () -> Bool) async {
        for _ in 0..<200 where !done() {
            await settle()
            if !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        await AgentServerConnection.cacheQueue.drain()
    }

    private func rows(_ prefix: String, _ count: Int) -> [TranscriptEntry] {
        (0..<count).map { TranscriptEntry(id: "\(prefix)\($0)", role: .assistant, text: "row \($0)") }
    }

    /// Kept on the device as a session last seen.
    private func keep(_ rows: [TranscriptEntry]) throws {
        try AgentServerConnection.cache.replace(key, with: rows)
        try AgentServerConnection.cache.setSyncState(SyncState(revision: 3, generation: 1), for: key)
    }

    private func earlier(_ rows: [TranscriptEntry], more: Bool?) -> AgentServerEvent {
        var e = Envelope(type: "earlier")
        e.session = "S"
        e.entries = rows
        e.more = more
        return .session(e)
    }

    func testPagesComeFromTheCacheBeforeTheServer() async throws {
        try keep(rows("r", 310))
        let transcript = host.transcript(for: "S")
        XCTAssertEqual(transcript.entries.first?.id, "r210", "the last 100 shown")
        XCTAssertTrue(transcript.hasEarlier)

        host.loadEarlier("S")
        host.loadEarlier("S")
        await settle { !transcript.loadingEarlier }
        XCTAssertEqual(transcript.entries.first?.id, "r10", "one page of 200, asked for twice")
        XCTAssertEqual(transcript.entries.count, 300)
        XCTAssertTrue(server.earlierAsked.isEmpty, "the server is not asked while the cache has rows")

        host.loadEarlier("S")
        await settle { !transcript.loadingEarlier }
        XCTAssertEqual(transcript.entries.first?.id, "r0")
        XCTAssertTrue(transcript.hasEarlier, "the server may have rows before the cache's first")

        host.loadEarlier("S")
        await settle { !server.earlierAsked.isEmpty }
        XCTAssertEqual(server.earlierAsked.map(\.before), ["r0"])
        server.deliver(earlier([], more: false))
        await settle { !transcript.hasEarlier }
        XCTAssertFalse(transcript.hasEarlier)
        XCTAssertEqual(transcript.entries.count, 310)
    }

    func testTheServersPageIsKeptAndShownAPageAtATime() async throws {
        try keep(rows("s", 10))
        let transcript = host.transcript(for: "S")
        XCTAssertFalse(transcript.hasEarlier)
        // The server says there are rows before its last ones.
        var delta = Envelope(type: "transcript")
        delta.entries = []
        delta.revision = 4
        delta.generation = 1
        delta.more = true
        transcript.sync(delta)
        XCTAssertTrue(transcript.hasEarlier)

        host.loadEarlier("S")
        await settle()
        XCTAssertEqual(server.earlierAsked.map(\.before), ["s0"])
        host.loadEarlier("S")
        await settle()
        XCTAssertEqual(server.earlierAsked.count, 1, "asked once while the page is on its way")

        server.deliver(earlier(rows("e", 120), more: true))
        await settle()
        XCTAssertEqual(transcript.entries.first?.id, "e20", "the last 100 of the server's page")
        XCTAssertEqual(transcript.entries.count, 110)
        XCTAssertTrue(transcript.hasEarlier)
        XCTAssertEqual(AgentServerConnection.cache.count(in: key), 130, "all of it kept")

        host.loadEarlier("S")
        await settle()
        XCTAssertEqual(transcript.entries.first?.id, "e0", "the rest from the cache")
        XCTAssertEqual(server.earlierAsked.count, 1)

        // A delta after the start was reached does not bring the row back.
        host.loadEarlier("S")
        await settle()
        XCTAssertEqual(server.earlierAsked.map(\.before), ["s0", "e0"])
        server.deliver(earlier([], more: false))
        await settle()
        XCTAssertFalse(transcript.hasEarlier)
        delta.revision = 5
        transcript.sync(delta)
        XCTAssertFalse(transcript.hasEarlier, "the server's more is about its own last rows")
    }

    /// The first row kept is a message by the id it had when it was sent,
    /// which the server doesn't know: asked before the next row in its
    /// place, and the message's copy in the page isn't a second one.
    func testARowTheServerCannotPlaceIsNotTheStart() async throws {
        let sent = TranscriptEntry(id: "sent-here", role: .user, text: "hello")
        try keep([sent] + rows("s", 10))
        let transcript = host.transcript(for: "S")
        host.loadEarlier("S")
        await settle()
        XCTAssertEqual(server.earlierAsked.map(\.before), ["sent-here"])
        server.deliver(earlier([], more: nil))
        await settle()
        XCTAssertEqual(server.earlierAsked.map(\.before), ["sent-here", "s0"])
        server.deliver(earlier(rows("e", 20) + [TranscriptEntry(id: "by-file", role: .user, text: "hello\n")], more: true))
        await settle { !transcript.loadingEarlier }
        XCTAssertEqual(transcript.entries.map(\.id), rows("e", 20).map(\.id) + ["sent-here"] + rows("s", 10).map(\.id))
        XCTAssertTrue(transcript.hasEarlier)
        XCTAssertEqual(AgentServerConnection.cache.count(in: key), 31, "kept so too")
    }

    /// None of its rows known to the server: no more asked for over and
    /// over, and the thread may go further back once it moves on.
    func testAThreadTheServerCannotPlaceAsksAgainOnceItMovesOn() async throws {
        try keep(rows("s", 4))
        let transcript = host.transcript(for: "S")
        host.loadEarlier("S")
        for _ in 0..<8 {
            await settle()
            server.deliver(earlier([], more: nil))
        }
        await settle { !transcript.loadingEarlier }
        XCTAssertEqual(server.earlierAsked.map(\.before), ["s0", "s1", "s2", "s3"])
        XCTAssertFalse(transcript.hasEarlier)
        XCTAssertEqual(transcript.entries.count, 4)
        var delta = Envelope(type: "transcript")
        delta.entries = [TranscriptEntry(id: "new", role: .assistant, text: "new")]
        delta.after = ["s3"]
        delta.revision = 4; delta.generation = 1; delta.more = true
        transcript.sync(delta)
        XCTAssertTrue(transcript.hasEarlier)
    }

    /// The server's last page, larger than one shown: the rest are still
    /// to come, from the cache.
    func testTheLastServerPageLargerThanOneShownKeepsGoing() async throws {
        try keep(rows("s", 10))
        let transcript = host.transcript(for: "S")
        var delta = Envelope(type: "transcript")
        delta.entries = []
        delta.revision = 4
        delta.generation = 1
        delta.more = true
        transcript.sync(delta)
        host.loadEarlier("S")
        await settle()
        server.deliver(earlier(rows("e", 150), more: false))
        await settle()
        XCTAssertEqual(transcript.entries.first?.id, "e50")
        XCTAssertTrue(transcript.hasEarlier, "50 rows still before these")
        host.loadEarlier("S")
        await settle()
        XCTAssertEqual(transcript.entries.first?.id, "e0")
        XCTAssertFalse(transcript.hasEarlier, "the server said there is nothing before")
        XCTAssertEqual(server.earlierAsked.count, 1)
    }

    /// A server that answers with rows the thread already has (one before
    /// 0.19, asked about a row past its own) ends the paging instead of
    /// leaving the spinner to ask for ever.
    func testAPageOfNothingNewEndsThePaging() async throws {
        try keep(rows("s", 10))
        let transcript = host.transcript(for: "S")
        var delta = Envelope(type: "transcript")
        delta.entries = []
        delta.revision = 4
        delta.generation = 1
        delta.more = true
        transcript.sync(delta)
        host.loadEarlier("S")
        await settle()
        server.deliver(earlier(rows("s", 5), more: true))
        await settle()
        XCTAssertEqual(transcript.entries.count, 10)
        XCTAssertFalse(transcript.hasEarlier)
    }

    /// Rows of tool calls and results alone, `count` of them.
    private func calls(_ prefix: String, _ count: Int) -> [TranscriptEntry] {
        (0..<count).map {
            $0 % 2 == 0 ? TranscriptEntry(id: "\(prefix)\($0)", role: .assistant, text: "", activities: ["Ran ls"])
                : TranscriptEntry(id: "\(prefix)\($0)", role: .tool, text: "out")
        }
    }

    /// A long run of calls is one row: read through to the message before
    /// it for one ask, and put in as one change.
    func testARunOfCallsIsReadThroughFromTheCache() async throws {
        try keep(rows("m", 50) + calls("c", 1000))
        let transcript = host.transcript(for: "S")
        XCTAssertEqual(transcript.entries.count, 100)
        host.loadEarlier("S")
        await settle { !transcript.loadingEarlier }
        XCTAssertEqual(transcript.entries.count, 1050, "the calls, and the messages before them")
        XCTAssertTrue(server.earlierAsked.isEmpty)
    }

    func testARunOfCallsIsReadThroughFromTheServer() async throws {
        let all = rows("m", 30) + calls("c", 500)
        try keep(all.suffix(100))
        let transcript = host.transcript(for: "S")
        var delta = Envelope(type: "transcript")
        delta.entries = []
        delta.revision = 4
        delta.generation = 1
        delta.more = true
        transcript.sync(delta)
        host.loadEarlier("S")
        for asked in 1...5 {
            await settle { server.earlierAsked.count == asked }
            XCTAssertEqual(transcript.entries.count, 100, "nothing put in until there is a message")
            let end = try XCTUnwrap(all.firstIndex { $0.id == server.earlierAsked.last?.before })
            let start = max(0, end - 100)
            server.deliver(earlier(Array(all[start..<end]), more: start > 0))
        }
        await settle { !transcript.loadingEarlier }
        XCTAssertEqual(server.earlierAsked.count, 5)
        XCTAssertEqual(transcript.entries.map(\.id), all.map(\.id))
        XCTAssertEqual(AgentServerConnection.cache.count(in: key), 530, "all of it kept")
        XCTAssertFalse(transcript.hasEarlier)
    }

    /// Replaced while its calls were read: what was gathered goes with it.
    func testAThreadReplacedMidwayTakesNothingOfTheOld() async throws {
        try keep(calls("c", 100))
        let transcript = host.transcript(for: "S")
        var whole = Envelope(type: "transcript")
        whole.entries = []
        whole.revision = 4
        whole.generation = 1
        whole.more = true
        transcript.sync(whole)
        host.loadEarlier("S")
        await settle { !server.earlierAsked.isEmpty }
        server.deliver(earlier(calls("b", 100), more: true))
        await settle { server.earlierAsked.count == 2 }
        whole.entries = rows("n", 5)
        whole.generation = 2
        whole.reset = true
        whole.more = false
        transcript.sync(whole)
        server.deliver(earlier(calls("a", 100), more: false))
        await settle()
        XCTAssertEqual(transcript.entries.map(\.id), rows("n", 5).map(\.id))
        XCTAssertFalse(transcript.loadingEarlier)
    }

    /// A thread of the last 100 of `all`, the server having the rest.
    private func threadEnding(_ all: [TranscriptEntry]) throws -> SessionTranscript {
        try keep(all.suffix(100))
        let transcript = host.transcript(for: "S")
        transcript.sync(delta([], revision: 4))
        return transcript
    }

    private func delta(_ rows: [TranscriptEntry], revision: Int) -> Envelope {
        var delta = Envelope(type: "transcript")
        delta.entries = rows
        delta.revision = revision
        delta.generation = 1
        delta.more = true
        return delta
    }

    /// Calls made while a run is read back go in at the end, and nothing
    /// of either is lost.
    func testCallsThatComeWhileARunIsReadGoInAtItsEnd() async throws {
        let all = rows("m", 10) + calls("c", 300)
        let transcript = try threadEnding(all)
        host.loadEarlier("S")
        await settle { server.earlierAsked.count == 1 }
        server.deliver(earlier(Array(all[110..<210]), more: true))
        await settle { server.earlierAsked.count == 2 }
        transcript.sync(delta(calls("new", 2), revision: 5))
        XCTAssertEqual(transcript.entries.count, 102)
        XCTAssertEqual(transcript.entries.last?.id, "new1", "shown at once")
        server.deliver(earlier(Array(all[10..<110]), more: true))
        await settle { server.earlierAsked.count == 3 }
        server.deliver(earlier(Array(all[0..<10]), more: false))
        await settle { !transcript.loadingEarlier }
        XCTAssertEqual(transcript.entries.map(\.id), (all + calls("new", 2)).map(\.id))
    }

    /// A server that stops answering midway: what was read shows, and the
    /// page it owes goes in when it comes.
    func testASlowServerHoldsBackNothingRead() async throws {
        AgentServerConnection.gatheredWait = .milliseconds(20)
        defer { AgentServerConnection.gatheredWait = .seconds(1) }
        let all = rows("m", 10) + calls("c", 300)
        let transcript = try threadEnding(all)
        host.loadEarlier("S")
        await settle { server.earlierAsked.count == 1 }
        server.deliver(earlier(Array(all[110..<210]), more: true))
        await settle { transcript.entries.count == 200 }
        XCTAssertEqual(transcript.entries.first?.id, all[110].id, "the page that came")
        XCTAssertTrue(transcript.hasEarlier)
        host.loadEarlier("S")
        await settle()
        XCTAssertEqual(server.earlierAsked.count, 2, "still on its way: not asked for twice")

        // The channel back: asked for again, and answered.
        host.askEarlierAgain()
        XCTAssertEqual(server.earlierAsked.map(\.before).suffix(2), [all[110].id, all[110].id])
        server.deliver(earlier(Array(all[0..<110].suffix(100)), more: true))
        await settle { server.earlierAsked.count == 4 }
        server.deliver(earlier(Array(all[0..<10]), more: false))
        await settle { !transcript.loadingEarlier }
        XCTAssertEqual(transcript.entries.map(\.id), all.map(\.id))
    }
}

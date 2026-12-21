// A client that was away catches up a page at a time, each page a request
// of its own: the thread is told of the catch-up as a whole, not page by
// page, so it does not step through what it missed in front of the person.

@testable import VisorClient
import VisorProtocol
import XCTest

@MainActor
final class CatchUpTests: XCTestCase {
    private func page(_ ids: [String], revision: Int, later: Bool) -> Envelope {
        var e = Envelope(type: "transcript")
        e.entries = ids.map { TranscriptEntry(id: $0, role: .assistant, text: "row " + $0) }
        e.revision = revision
        e.generation = 1
        if later { e.later = true }
        return e
    }

    /// Waits, up to five seconds, for a condition.
    private func until(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// A thread opened and settled: no frame running.
    private func settled(frame: UInt64) async -> SessionTranscript {
        SessionTranscript.frame = frame
        let t = SessionTranscript()
        t.sync(page(["a"], revision: 1, later: false))
        await until { !t.inFrame }
        return t
    }

    func testACatchUpIsToldOnceWhenItsLastPageIsIn() async {
        let usual = SessionTranscript.frame
        defer { SessionTranscript.frame = usual }
        let t = await settled(frame: 2_000_000_000)
        let start = t.announced

        t.sync(page(["b", "c"], revision: 9, later: true))
        t.sync(page(["d", "e"], revision: 9, later: true))
        XCTAssertEqual(t.announced, start, "a page with more to follow was told")

        t.sync(page(["f"], revision: 9, later: false))
        XCTAssertEqual(t.announced, start + 1, "the catch-up was not told once its last page was in")
        XCTAssertEqual(t.entries.map(\.id), ["a", "b", "c", "d", "e", "f"])
        XCTAssertEqual(t.revision, 9)
    }

    /// A catch-up longer than its patience (a link too slow for its pages
    /// to be waited for): what is in so far is told once a frame.
    func testACatchUpThatOutlastsItsPatienceIsToldAtMostOnceAFrame() async {
        let usual = SessionTranscript.frame, patience = SessionTranscript.catchUpPatience
        defer {
            SessionTranscript.frame = usual
            SessionTranscript.catchUpPatience = patience
        }
        SessionTranscript.catchUpPatience = 200_000_000
        let t = await settled(frame: 200_000_000)
        let start = t.announced
        let began = ContinuousClock.now

        t.sync(page(["b"], revision: 9, later: true))
        XCTAssertEqual(t.announced, start)
        // Still going after a frame: what is in so far is told then.
        await until { t.announced > start }
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - began, .milliseconds(200))
        XCTAssertEqual(t.announced, start + 1)

        // The last page: within half a frame of the last telling, it waits
        // for the frame's end rather than being told twice in quick
        // succession; later than that (a slow runner reaching here late),
        // it is told at once. Either way, told once more.
        let half = Duration.nanoseconds(Int64(SessionTranscript.frame / 2))
        let toldAgo = ContinuousClock.now - (t.lastTold ?? began)
        t.sync(page(["c"], revision: 9, later: false))
        if toldAgo < half - .milliseconds(10) {
            XCTAssertEqual(t.announced, start + 1, "told \(toldAgo) ago: waits for the frame's end")
        } else if toldAgo >= half + .milliseconds(10) {
            XCTAssertEqual(t.announced, start + 2, "told \(toldAgo) ago: told at once")
        }
        await until { t.announced > start + 1 }
        XCTAssertEqual(t.announced, start + 2)
        XCTAssertEqual(t.entries.map(\.id), ["a", "b", "c"])
    }

    /// A session come back to from the background, caught up in pages
    /// each slower than a frame (a phone's link just back): told once,
    /// with every page in. Each telling of new rows takes a following
    /// thread to its end, and a catch-up told page by page went there once
    /// a page, a visible jump each time.
    func testACatchUpIsToldOnceHoweverSlowItsPages() async {
        let usual = SessionTranscript.frame
        defer { SessionTranscript.frame = usual }
        let t = await settled(frame: 200_000_000)
        let start = t.announced

        t.sync(page(["b"], revision: 9, later: true))
        try? await Task.sleep(nanoseconds: 300_000_000)
        t.sync(page(["c"], revision: 9, later: true))
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(t.announced, start, "the thread was told of the catch-up before its last page")
        t.sync(page(["d"], revision: 9, later: false))
        await until { t.announced > start }
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(t.announced, start + 1, "the catch-up was told more than once")
        XCTAssertEqual(t.entries.map(\.id), ["a", "b", "c", "d"])
        XCTAssertTrue(t.caughtUp, "the catch-up was not told as history")
    }

    /// Back from the background, the first answer's rows are what the
    /// thread missed, told as history (one jump to its end); the reply
    /// after them is a reply again.
    func testWhatTheFirstSyncBringsAfterTheBackgroundIsHistory() async {
        let usual = SessionTranscript.frame
        defer { SessionTranscript.frame = usual }
        let t = await settled(frame: 200_000_000)
        let start = t.announced

        t.expectCatchUp()
        t.sync(page(["b", "c"], revision: 9, later: false))
        XCTAssertEqual(t.announced, start + 1)
        XCTAssertTrue(t.caughtUp, "what came while away was not told as history")

        await until { !t.inFrame }
        let before = t.announced
        t.sync(page(["d"], revision: 10, later: false))
        XCTAssertEqual(t.announced, before + 1)
        XCTAssertFalse(t.caughtUp, "a reply after the catch-up was told as history")
    }

    /// Back from the background with nothing new: the reply that comes
    /// later is a reply.
    func testNothingNewAfterTheBackgroundLeavesTheNextRowsAReply() async {
        let usual = SessionTranscript.frame
        defer { SessionTranscript.frame = usual }
        let t = await settled(frame: 200_000_000)

        t.expectCatchUp()
        t.upToDate()
        t.sync(page(["b"], revision: 9, later: false))
        XCTAssertFalse(t.caughtUp)
    }
}

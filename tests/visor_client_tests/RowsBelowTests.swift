// Rows far below the reader aren't given to the thread to draw: they come a
// page at a time as the reader comes down, or all at once for a message sent.
// All of them stay held, so nothing about a sync or the cache changes.

@testable import VisorClient
import VisorProtocol
import XCTest

@MainActor
final class RowsBelowTests: XCTestCase {
    private func row(_ index: Int, call: Bool = false) -> TranscriptEntry {
        TranscriptEntry(id: "r\(index)", role: .assistant, text: call ? "" : "row \(index)", activities: call ? ["Bash: ls"] : [])
    }

    private func thread(_ count: Int, calls: Range<Int> = 0..<0) -> SessionTranscript {
        let t = SessionTranscript()
        t.entries = (0..<count).map { row($0, call: calls.contains($0)) }
        return t
    }

    func testRowsFarBelowTheScreenArentDrawnAndStayHeld() {
        let t = thread(1000)
        XCTAssertFalse(t.endsShort)
        XCTAssertEqual(t.keepBack(below: "r100", keeping: 400, atLeast: 100), 499)
        XCTAssertEqual(t.shownEntries.last?.id, "r500", "four pages kept below the last row on screen")
        XCTAssertEqual(t.shownEntries.count, 501)
        XCTAssertEqual(t.entries.count, 1000)
        XCTAssertTrue(t.endsShort)
        XCTAssertEqual(t.newBelow, 0)
        // Further up, and only a page or more at a time.
        XCTAssertEqual(t.keepBack(below: "r50", keeping: 400, atLeast: 100), 0)
        XCTAssertEqual(t.keepBack(below: "r0", keeping: 400, atLeast: 100), 100)
        XCTAssertEqual(t.shownEntries.last?.id, "r400")
    }

    func testNothingIsKeptBackNearTheEndOrForARowNotDrawn() {
        let t = thread(500)
        XCTAssertEqual(t.keepBack(below: "r99", keeping: 400, atLeast: 100), 0)
        XCTAssertEqual(t.keepBack(below: "elsewhere", keeping: 400), 0)
        XCTAssertFalse(t.endsShort)
        XCTAssertEqual(t.shownEntries.count, 500)
    }

    func testTheReaderComingDownGetsAPageAtATime() {
        let t = thread(650)
        t.keepBack(below: "r49", keeping: 400)
        XCTAssertEqual(t.shownEntries.count, 450)
        t.showLater(100, atMost: 4000)
        XCTAssertEqual(t.shownEntries.count, 550)
        XCTAssertTrue(t.endsShort)
        t.showLater(100, atMost: 4000)
        XCTAssertEqual(t.shownEntries.count, 650)
        XCTAssertFalse(t.endsShort)
        t.showLater(100, atMost: 4000)
        XCTAssertEqual(t.shownEntries.count, 650)
    }

    /// A page of tool calls alone is one short row: the next comes with it.
    func testAPageOfToolCallsBringsTheNext() {
        let t = thread(1000, calls: 400..<720)
        t.keepBack(below: "r0", keeping: 399)
        XCTAssertEqual(t.shownEntries.count, 400)
        t.showLater(100, atMost: 4000)
        XCTAssertEqual(t.shownEntries.count, 800)
        let long = thread(1000, calls: 400..<1000)
        long.keepBack(below: "r0", keeping: 399)
        long.showLater(100, atMost: 200)
        XCTAssertEqual(long.shownEntries.count, 600, "and no more than so many at once")
    }

    func testMessagesThatComeMeanwhileAreCountedAndNotDrawn() {
        let t = thread(1000)
        t.keepBack(below: "r100", keeping: 400)
        t.entries += [row(1000), row(1001, call: true), row(1002)]
        XCTAssertEqual(t.newBelow, 2, "messages, not tool calls")
        XCTAssertEqual(t.shownEntries.last?.id, "r500")
        t.showLater(100, atMost: 4000)
        XCTAssertEqual(t.newBelow, 0, "counted from the last page on")
        t.showEnd()
        XCTAssertEqual(t.shownEntries.last?.id, "r1002")
        XCTAssertFalse(t.endsShort)
    }

    func testAThreadReplacedOrLeftIsDrawnToItsEnd() {
        let t = thread(1000)
        t.keepBack(below: "r100", keeping: 400)
        t.entries = [TranscriptEntry(id: "other", role: .user, text: "another branch")]
        XCTAssertEqual(t.shownEntries.map(\.id), ["other"])
        let left = thread(1000)
        left.keepBack(below: "r100", keeping: 400)
        left.release()
        left.entries = (0..<1000).map { row($0) }
        XCTAssertFalse(left.endsShort)
    }
}

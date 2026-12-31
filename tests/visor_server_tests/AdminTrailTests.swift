import Foundation
import Testing
import VisorProtocol
@testable import VisorServer

/// What is shown of the admin trail, and how much of its file is read for it.
@MainActor
struct AdminTrailTests {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("trail-\(UUID().uuidString)/admin-audit.jsonl", isDirectory: false)

    private func step(_ event: AdminAuditEntry.Event, _ number: Int, detail: String = "") -> AdminAuditEntry {
        AdminAuditEntry(at: Double(number), event: event, request: "p1", session: "s1", title: "Coordinator", by: "an admin session (Coordinator)",
                        detail: detail.isEmpty ? "step \(number)" : detail)
    }

    private func written(_ entries: [AdminAuditEntry]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try entries.reduce(into: Data()) { $0 += try JSONEncoder().encode($1) + Data([0x0A]) }.write(to: file)
    }

    private func removed() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    /// 500 tool calls push nothing else out: not from the file, nor as they come.
    @Test func manyToolCallsLeaveAnOlderMoveInSight() throws {
        defer { removed() }
        let trail = AdminTrail(file: file)
        trail.record(step(.movedIn, 1))
        trail.record(step(.administers, 2))
        trail.record(step(.githubWrite, 3))
        trail.record(step(.nimbusCall, 4))
        #expect(trail.recent().count == 4, "read once, so that the rest is kept as it comes")
        for number in 5..<505 { trail.record(step(.toolCall, number)) }
        for one in [trail, AdminTrail(file: file)] {
            let shown = one.recent()
            #expect(shown.prefix(4).map(\.event) == [.movedIn, .administers, .githubWrite, .nimbusCall])
            #expect(shown.dropFirst(4).map(\.at) == (455..<505).map(Double.init), "the last 50 calls, in order")
        }
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").count
        #expect(lines == 504, "nothing goes from the file")
    }

    /// Each kind of call has its own last ones, and the rest its own 200.
    @Test func eachGroupHasItsOwnLastSteps() throws {
        defer { removed() }
        let events: [AdminAuditEntry.Event] = [.githubWrite, .nimbusCall, .toolCall, .file, .visorTool]
        try written((0..<1500).map { step(events[$0 % 5], $0) })
        let shown = AdminTrail(file: file).recent()
        for event in events.prefix(3) { #expect(shown.count { $0.event == event } == 50) }
        #expect(shown.count { $0.event == .file } == 100 && shown.count { $0.event == .visorTool } == 100)
        #expect(shown.map(\.at) == shown.map(\.at).sorted() && shown.last?.at == 1499)
    }

    /// Read from the end, as far as needed: calls beyond those shown aren't decoded, a line that
    /// lies across two pieces is whole, and one that can't be read costs nothing but itself.
    @Test func theFileIsReadFromItsEnd() throws {
        defer { removed() }
        let long = String(repeating: "é", count: 300)
        try written([step(.movedIn, 0)] + (1..<6000).map { step(.toolCall, $0, detail: "apps: \(long) → 200") })
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"event\":\"later\n".utf8))
        try handle.close()
        #expect(try Data(contentsOf: file).count > 3 << 20, "more than one piece")
        let trail = AdminTrail(file: file)
        #expect(trail.recent().first?.event == .movedIn && trail.recent().count == 51)
        #expect(trail.decoded == 52, "the 50 calls shown, the move, and the line that isn't one: once for both looks")
        // A detail that has a call's words in it is still what its event says.
        trail.record(step(.file, 7000, detail: "sent: \"event\":\"toolCall\""))
        #expect(AdminTrail(file: file).recent().last?.event == .file)
    }

    @Test func noFileIsNoSteps() {
        #expect(AdminTrail(file: file).recent().isEmpty)
    }
}

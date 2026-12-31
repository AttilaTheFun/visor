// `wake_me` and `wake_ups` (VisorServer+WakeUps): a wake-up set, listed and
// cancelled by its id; refused outside its bounds; what's due goes to its
// session as one turn, joined, after any turn under way (queued, never an
// interruption); a repeating one set again from when it went over, and
// dropped once done; kept with the session's record, and dropped when it's
// archived.

import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

/// An agent that writes down what it is sent.
@MainActor
private final class WokenAgent: AgentProcess {
    let events: AsyncStream<AgentEvent>
    private let emit: AsyncStream<AgentEvent>.Continuation
    var skipPermissions = true
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }
    var said: [String] = []

    init() { (events, emit) = AsyncStream.makeStream() }

    func send(_ text: String) throws { said.append(text) }
    func start() throws {}
    func startsTurn(_ text: String) -> Bool { true }
    func interrupt() { said.append("stop") }
    func stop() {}
    func end(within deadline: Duration) async {}
}

extension ServerTests {
@Suite @MainActor final class WakeUpTests {
    private var server: VisorServer!
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    init() async throws {
        TestPlatform.install()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-wake-ups-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: UInt16(ServerTestCase.freePort()))
    }

    isolated deinit {
        server.stop()
    }

    private func session(_ id: String, busy: Bool = false) -> (SessionRecord, WokenAgent) {
        var info = SessionInfo(id: id, agent: .codex, cwd: "/tmp", title: "Waits \(id)", created: 0)
        info.busy = busy
        let agent = WokenAgent()
        let record = SessionRecord(info: info, process: agent)
        server.sessions.append(record)
        return (record, agent)
    }

    private func ask(_ arguments: JSONValue) -> Envelope {
        var envelope = Envelope(type: "agent")
        envelope.mode = "wakeMe"
        envelope.text = arguments.encoded()
        envelope.id = "ask"
        return envelope
    }

    private func set(_ record: SessionRecord, _ arguments: [String: JSONValue]) -> Envelope {
        server.wakeMe(ask(.object(arguments)), caller: record, now: now)
    }

    @Test func oneIsSetListedAndCancelledByItsID() throws {
        let (record, _) = session("set")
        let reply = set(record, ["text": .string("Look at CI run 42"), "in_seconds": .number(600)])
        #expect(reply.error == nil, "\(reply.error ?? "")")
        let wakeUp = try #require(record.wakeUps.first)
        #expect(wakeUp.id.hasPrefix("w-") && wakeUp.due == now.addingTimeInterval(600) && wakeUp.every == nil)
        #expect(reply.text?.contains(wakeUp.id) == true && reply.text?.contains("End your turn") == true)
        let listed = server.listWakeUps(Envelope(type: "agent"), caller: record, now: now).text ?? ""
        #expect(listed == "\(wakeUp.id): in 600 s: Look at CI run 42")
        let at = set(record, ["text": .string("At a time"), "at": .string("2033-05-18T04:00:00Z")])
        #expect(at.error == nil && record.wakeUps.last?.due == VisorServer.wakeDate("2033-05-18T04:00:00Z"))
        #expect(set(record, ["cancel": .string(wakeUp.id)]).text == "Cancelled \(wakeUp.id).")
        #expect(record.wakeUps.count == 1 && record.wakeUps.first?.text == "At a time")
        #expect(set(record, ["cancel": .string("w-nope00")]).error != nil)
    }

    @Test func itsBoundsAreSaid() {
        let (record, _) = session("bounds")
        #expect(set(record, ["in_seconds": .number(600)]).error?.contains("needs `text`") == true)
        #expect(set(record, ["text": .string("x")]).error?.contains("in_seconds") == true)
        #expect(set(record, ["text": .string("x"), "in_seconds": .number(5)]).error != nil, "too soon")
        #expect(set(record, ["text": .string("x"), "in_seconds": .number(8 * 24 * 3600)]).error != nil, "too late")
        #expect(set(record, ["text": .string("x"), "at": .string("2001-01-01T00:00:00Z")]).error != nil, "past")
        #expect(set(record, ["text": .string("x"), "in_seconds": .number(60), "every_seconds": .number(60)]).error?.contains("300") == true)
        #expect(set(record, ["text": .string("x"), "in_seconds": .number(60), "every_seconds": .number(300), "count": .number(0)]).error != nil)
        #expect(set(record, ["text": .string("x"), "in_seconds": .number(60), "every_seconds": .number(300), "count": .number(101)]).error != nil)
        #expect(record.wakeUps.isEmpty)
        for index in 0..<WakeUp.mostPending {
            #expect(set(record, ["text": .string("n\(index)"), "in_seconds": .string("120")]).error == nil, "a number as a string too")
        }
        #expect(set(record, ["text": .string("one more"), "in_seconds": .number(120)]).error?.contains("10 wake-ups pending") == true)
    }

    /// What's due together goes over as one turn; what isn't stays.
    @Test func whatsDueGoesOverAsOneTurn() throws {
        let (record, agent) = session("due")
        _ = set(record, ["text": .string("First"), "in_seconds": .number(60)])
        _ = set(record, ["text": .string("Second"), "in_seconds": .number(90)])
        _ = set(record, ["text": .string("Later"), "in_seconds": .number(3600)])
        let ids = record.wakeUps.map(\.id)
        server.wakeDueSessions(now: now.addingTimeInterval(100))
        let turn = try #require(agent.said.last)
        #expect(agent.said.count == 1, "\(agent.said)")
        #expect(turn.contains("Wake-up \(ids[0])") && turn.contains("First") && turn.contains("Wake-up \(ids[1])") && turn.contains("Second"))
        #expect(!turn.contains("Later"))
        #expect(record.wakeUps.map(\.id) == [ids[2]])
        server.wakeDueSessions(now: now.addingTimeInterval(200))
        #expect(agent.said.count == 1, "nothing more due")
    }

    /// A session at work: the wake-up waits its turn, queued; nothing stops.
    @Test func aWorkingSessionIsNeverInterrupted() {
        let (record, agent) = session("busy", busy: true)
        _ = set(record, ["text": .string("Look again"), "in_seconds": .number(60)])
        server.wakeDueSessions(now: now.addingTimeInterval(61))
        #expect(!agent.said.contains("stop"), "no interruption")
        #expect(agent.said.isEmpty)
        #expect(record.info.queued.contains { $0.contains("Look again") }, "\(record.info.queued)")
        #expect(record.wakeUps.isEmpty)
    }

    /// Until it's cancelled: past any count, once at a time while its last
    /// turn waits, and gone when cancelled.
    @Test func anEndlessOneGoesOnUntilItsCancelled() throws {
        let (record, _) = session("endless", busy: true)
        #expect(set(record, ["text": .string("x"), "in_seconds": .number(60), "until_cancelled": .bool(true)]).error != nil, "how often isn't said")
        #expect(set(record, ["text": .string("x"), "in_seconds": .number(60), "every_seconds": .number(300), "count": .number(3),
                             "until_cancelled": .bool(true)]).error != nil, "one or the other")
        #expect(record.wakeUps.isEmpty)
        let reply = set(record, ["text": .string("Watch"), "in_seconds": .number(300), "every_seconds": .number(300), "until_cancelled": .bool(true)])
        let id = try #require(record.wakeUps.first?.id)
        #expect(reply.text?.contains("\(id): in 300 s, then every 300 s until cancelled: Watch") == true, "\(reply.text ?? reply.error ?? "")")
        // Kept with its session, and still endless.
        #expect(try JSONDecoder().decode(WakeUp.self, from: JSONEncoder().encode(record.wakeUps[0])).endless)
        for time in 1...(WakeUp.mostTimes + 5) {
            server.wakeDueSessions(now: now.addingTimeInterval(Double(time) * 300))
            #expect(record.info.queued.count == 1, "one waits, however long: \(record.info.queued.count)")
        }
        // Its turn taken, the next is told.
        record.info.queued = []
        let last = now.addingTimeInterval(Double(WakeUp.mostTimes + 6) * 300)
        server.wakeDueSessions(now: last)
        #expect(record.info.queued.count == 1 && record.wakeUps.first?.due == last.addingTimeInterval(300))
        #expect(set(record, ["cancel": .string(id)]).error == nil && record.wakeUps.isEmpty)
    }

    /// Every so often: set again from when it went over (one turn for what
    /// a server that was down missed), and dropped after its count.
    @Test func aRepeatingOneGoesOverItsCountTimes() throws {
        let (record, agent) = session("every")
        _ = set(record, ["text": .string("Poll"), "in_seconds": .number(60), "every_seconds": .number(300), "count": .number(2)])
        server.wakeDueSessions(now: now.addingTimeInterval(4000))
        let again = try #require(record.wakeUps.first)
        #expect(again.remaining == 1 && again.due == now.addingTimeInterval(4300))
        #expect(agent.said.count == 1)
        // Its turn over: the next goes over at once.
        record.info.busy = false
        server.wakeDueSessions(now: now.addingTimeInterval(4300))
        #expect(agent.said.count == 2 && record.wakeUps.isEmpty)
    }

    /// Kept with the session's record; dropped when it's archived.
    @Test func keptWithTheSessionAndDroppedWhenArchived() throws {
        let (record, _) = session("kept")
        _ = set(record, ["text": .string("Later"), "in_seconds": .number(600), "every_seconds": .number(600), "count": .number(3)])
        let data = try JSONEncoder().encode(record.stored)
        let read = try JSONDecoder().decode(StoredSession.self, from: data)
        #expect(read.wakeUps == record.wakeUps)
        record.setArchived(true)
        #expect(record.wakeUps.isEmpty && record.stored.wakeUps == nil)
    }
}
}

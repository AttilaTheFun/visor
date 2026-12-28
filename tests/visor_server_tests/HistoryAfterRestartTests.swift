// What a server just started says of a conversation it holds only the last
// rows of, before its file is read again: never that they are all of it
// when they aren't, or aren't known to be. Told so, a client replaced the
// history it had kept with them (28 Dec 2026).

import Foundation
import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class HistoryAfterRestartTests {
    private let root: URL

    init() throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-history-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
    }

    isolated deinit { try? FileManager.default.removeItem(at: root) }

    private func rows(_ range: Range<Int>) -> [TranscriptEntry] {
        range.map { TranscriptEntry(id: "r\($0)", role: .assistant, text: "row \($0)") }
    }

    private func process() -> any AgentProcess { IdleProcess(agent: .claude, cwd: "/tmp", skipPermissions: true, resume: nil) }

    /// A driven session of `count` rows, over a restart of the server.
    private func restarted(_ id: String, agent: AgentKind = .claude, rows count: Int) throws -> (VisorServer, SessionRecord) {
        let before = VisorServer(port: ServerTestCase.freePort())
        let record = before.takeDriven(SessionInfo(id: id, agent: agent, cwd: "/tmp", title: id, created: 0), process: process())
        record.move = AgentJobMove(agent: "a", session: id, title: id, resume: "", cwd: "/tmp", runsOn: "container")
        record.replaceEntriesForTesting(rows(0..<count))
        before.saveArchiveNow()
        before.stop()
        let after = VisorServer(port: ServerTestCase.freePort())
        return (after, try #require(after.session(id)))
    }

    @Test func theLastRowsOfALongConversationSayWhatTheyFollow() async throws {
        let (server, record) = try restarted("s-long", rows: 300)
        defer { server.stop() }
        let whole = record.transcriptEnvelope
        #expect(whole.reset == true && whole.entries?.count == SessionRecord.servedRows)
        #expect(whole.entries?.first?.id == "r200")
        #expect(whole.more == true, "not the whole conversation")
        #expect(whole.follows == "r199", "a client with that row keeps all before it")

        // Kept over a second restart too, with no row new since.
        server.saveArchiveNow()
        server.stop()
        let again = VisorServer(port: ServerTestCase.freePort())
        defer { again.stop() }
        #expect(again.session("s-long")?.transcriptEnvelope.follows == "r199")

        // With no file to look in, it can't say there is nothing before.
        let earlier = await record.earlier(before: "r200")
        #expect(earlier.entries?.isEmpty == true && earlier.more == nil)
    }

    /// Antigravity's conversation is in no log Visor reads: all its rows come
    /// back, a page at a time.
    @Test func aConversationWithNoLogIsKeptWhole() async throws {
        let (server, record) = try restarted("s-agy", agent: .antigravity, rows: 300)
        defer { server.stop() }
        #expect(record.entries.count == 300)
        let whole = record.transcriptEnvelope
        #expect(whole.entries?.count == SessionRecord.servedRows && whole.entries?.first?.id == "r200" && whole.more == true)
        let page = await record.earlier(before: "r200")
        #expect(page.entries?.first?.id == "r100" && page.entries?.count == 100 && page.more == true)
        #expect(await record.earlier(before: "r100").more == false)
    }

    @Test func aShortConversationIsAllOfIt() async throws {
        let (server, record) = try restarted("s-short", rows: 5)
        defer { server.stop() }
        #expect(record.transcriptEnvelope.more == false)
        #expect(record.transcriptEnvelope.follows == "", "from its start")
        #expect(await record.earlier(before: "r0").more == false)
    }

    /// Kept by a build that didn't write down whether there was more.
    @Test func rowsKeptByAnEarlierBuildMayHaveMoreBeforeThem() {
        func record(_ count: Int, driven: Bool) -> SessionRecord {
            let record = SessionRecord(info: SessionInfo(id: "s", agent: .claude, cwd: "/tmp", title: "", created: 0), process: process(),
                                       entries: rows(0..<count))
            record.driven = driven
            record.takeUp(moreBefore: nil, follows: nil)
            return record
        }
        for record in [record(100, driven: true), record(20, driven: true), record(100, driven: false)] {
            #expect(record.transcriptEnvelope.more == true)
            #expect(record.transcriptEnvelope.follows == nil, "not known: never \"\", which says it's the start")
        }
        #expect(record(20, driven: false).transcriptEnvelope.follows == "")
    }
}
}

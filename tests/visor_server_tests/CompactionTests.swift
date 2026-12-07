// A compaction's end: the context's size after it when Claude Code says
// it; else the last reading is the size it was, so a session says it was
// compacted, from what, until the next request says what it holds now.

import Foundation
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class CompactionTests {
    private var server: VisorServer!

    init() async throws {
        TestPlatform.install()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-compaction-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: 7979)
    }

    isolated deinit {
        server.stop()
    }

    /// Claude Code's lines, as ClaudeProcess hands them on: a request's
    /// tokens, the context; a compaction's boundary, compacted.
    private func feed(_ line: String, to record: SessionRecord) {
        for output in ClaudeOutput.parse(line) {
            switch output {
            case .assistant(_, let tokens, _) where tokens > 0:
                server.handle(.context(used: tokens, limit: 1_000_000), from: record)
            case .compacted(let before, let after):
                server.handle(ClaudeProcess.compaction(before: before, after: after), from: record)
            default:
                break
            }
        }
    }

    private static func assistant(tokens: Int) -> String {
        #"{"type":"assistant","message":{"id":"m","model":"claude-opus-5-5","content":[{"type":"text","text":"ok"}],"#
            + #""usage":{"input_tokens":4,"cache_creation_input_tokens":0,"cache_read_input_tokens":\#(tokens - 4)}}}"#
    }

    private func session(_ id: String) -> SessionRecord {
        let record = SessionRecord(info: SessionInfo(id: id, agent: .claude, cwd: "/tmp", title: id, created: 0),
                                   process: IdleProcess(agent: .claude, cwd: "/tmp", skipPermissions: true, resume: nil), entries: [])
        server.sessions.append(record)
        return record
    }

    /// A boundary that says the size after it (Claude Code's post_tokens)
    /// is the context at once.
    @Test func testABoundaryWithItsSizeAfterIsTheContextAtOnce() throws {
        let boundary = #"{"type":"system","subtype":"compact_boundary","session_id":"s","uuid":"u","#
            + #""compact_metadata":{"trigger":"manual","pre_tokens":918000,"post_tokens":15784}}"#
        #expect(ClaudeOutput.parse(boundary) == [.compacted(before: 918_000, after: 15_784)])
        let record = session("P")
        feed(Self.assistant(tokens: 917_500), to: record)
        feed(boundary, to: record)
        #expect(record.info.contextUsed == 15_784)
        #expect(record.info.contextCompacted == nil)
        #expect(record.info.contextLimit == 1_000_000, "the window is the model's, compacted or not")
        #expect((SessionInfo(json: record.info.json)?.contextUsed) == 15_784)
    }

    /// One that doesn't: compacted, from what it held, until the next
    /// request says its size.
    @Test func testACompactionClearsTheContextUntilTheNextRequestMeasuresIt() throws {
        let boundary = #"{"type":"system","subtype":"compact_boundary","session_id":"s","uuid":"u","#
            + #""compact_metadata":{"trigger":"auto","pre_tokens":918000}}"#
        #expect(ClaudeOutput.parse(boundary) == [.compacted(before: 918_000, after: nil)])

        let record = session("A")
        feed(Self.assistant(tokens: 917_500), to: record)
        #expect(record.info.contextUsed == 917_500)
        #expect(record.info.contextCompacted == nil)

        feed(boundary, to: record)
        #expect(record.info.contextUsed == nil)
        #expect(record.info.contextCompacted == 918_000)
        #expect(record.info.contextLimit == 1_000_000, "the window is the model's, compacted or not")
        // To the clients, and kept, as it is.
        let told = try #require(SessionInfo(json: record.info.json))
        #expect(told.contextCompacted == 918_000)
        #expect(told.contextUsed == nil)
        let kept = try JSONDecoder().decode(SessionInfo.self, from: JSONEncoder().encode(record.info))
        #expect(kept.contextCompacted == 918_000)

        feed(Self.assistant(tokens: 21_000), to: record)
        #expect(record.info.contextUsed == 21_000)
        #expect(record.info.contextCompacted == nil)
        #expect((SessionInfo(json: record.info.json)?.contextCompacted) == nil)
    }

    /// A boundary that doesn't say its size is compacted from the last
    /// reading.
    @Test func testABoundaryWithoutItsSizeIsCompactedFromTheLastReading() {
        let record = session("B")
        feed(Self.assistant(tokens: 400_000), to: record)
        feed(#"{"type":"system","subtype":"compact_boundary"}"#, to: record)
        #expect(record.info.contextUsed == nil)
        #expect(record.info.contextCompacted == 400_000)
    }
}
}

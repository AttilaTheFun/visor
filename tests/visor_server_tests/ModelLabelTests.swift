// The model a session's label names is the one that answered last, whatever
// names the agent's list goes by: Claude Code lists its newest models by
// alias alone ("opus") beside older ones by full name ("claude-opus-5").
// From 0.109.1 a session answered by Opus 5.6 said it had fallen back to
// Opus 5, that being the longest name in "claude-opus-5-6".

import AgentProtocol
import Foundation
@testable import VisorAgent
@testable import VisorDriver
@testable import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class ModelLabelTests {
    /// Claude Code 2.1.356's answer to `initialize`, its models as it lists them.
    private static let answer: String = {
        let models = [("default", "claude-opus-5-6", "Default (recommended)"), ("opus", "claude-opus-5-6", "Opus 5.6"),
                      ("fable", "claude-fable-5-2", "Fable 5.2"), ("sonnet", "claude-sonnet-5-6", "Sonnet 5.6"), ("haiku", "claude-haiku-5-5", "Haiku 5.5")]
            + [("claude-opus-5-5", "Opus 5.5"), ("claude-sonnet-5-5", "Sonnet 5.5"), ("claude-fable-5-1", "Fable 5.1"),
               ("claude-haiku-4-5-20251001", "Haiku 4.5"), ("claude-sonnet-5", "Sonnet 5"), ("claude-opus-5", "Opus 5"),
               ("claude-fable-5", "Fable 5"), ("claude-opus-4-8", "Opus 4.8")].map { ($0.0, $0.0, $0.1) }
        let list = models.map { #"{"value":"\#($0.0)","resolvedModel":"\#($0.1)","displayName":"\#($0.2)"}"# }.joined(separator: ",")
        return #"{"type":"control_response","response":{"subtype":"success","request_id":"visor-models","response":{"models":[\#(list)]}}}"#
    }()

    private let root: URL

    init() throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-model-label-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        ClaudeHarness.asked.withLock { $0 = ClaudeHarness.Asked() }
        _ = ClaudeHarness.take(ClaudeHarness.models(inLine: Self.answer))
        // A list that loses models is taken when it's said twice.
        _ = ClaudeHarness.take(ClaudeHarness.models(inLine: Self.answer))
    }

    isolated deinit {
        ClaudeHarness.asked.withLock { $0 = ClaudeHarness.Asked() }
        try? FileManager.default.removeItem(at: root)
    }

    /// The list as a client gets it.
    private func catalog(_ server: VisorServer) throws -> AgentCatalog {
        let sent = try #require(server.catalogs().first { $0.agent == .claude })
        return try #require(AgentCatalog(json: sent.json))
    }

    /// What the label marks as fallen back to, for `session` as a client
    /// gets it; nil when it runs the chosen model.
    private func fallback(_ server: VisorServer, _ session: String = "label") throws -> String? {
        let record = try #require(server.session(session))
        let info = try #require(SessionInfo(json: record.info.json))
        return try catalog(server).fallback(from: info.model, to: info.reportedModel)?.title
    }

    private func wait(_ until: @MainActor () -> Bool) async {
        for _ in 0..<300 where !until() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aFallbackEndsWhenTheChosenModelAnswersAgainAndStaysEnded() async throws {
        let server = VisorServer(port: ServerTestCase.freePort())
        let process = DrivenProcess()
        let record = server.takeDriven(SessionInfo(id: "label", agent: .claude, cwd: "/tmp", title: "Label", model: "opus", created: 0), process: process)
        process.wrapperProtocol = 5
        var sent: [String] = []
        _ = process.attach { message in
            if case .model(let change) = message.message { MainActor.assumeIsolated { sent.append(change.model) } }
        }
        func answered(by model: String, compacted: Int64 = 0) async {
            process.take(.with { $0.state = .with { $0.model = model; $0.contextCompacted = compacted } })
            await wait { record.info.reportedModel == model && (compacted == 0 || record.info.contextCompacted == Int(compacted)) }
            #expect(record.info.reportedModel == model)
        }
        await answered(by: "claude-opus-5-6")
        #expect(try fallback(server) == nil, "the chosen one")
        await answered(by: "claude-opus-4-8")
        #expect(try fallback(server) == "Opus 4.8", "it fell back")
        await answered(by: "claude-opus-5-6")
        #expect(try fallback(server) == nil, "the chosen one again")
        await answered(by: "claude-opus-5-6", compacted: 918_000)
        #expect(try fallback(server) == nil, "after a compaction")

        // The one it runs, chosen again: nothing to ask for.
        server.perform(.settings(session: "label", model: "opus", effort: nil), from: nil)
        #expect(sent.isEmpty && record.info.modelAsked == nil, "\(sent)")

        server.saveArchiveNow()
        server.stop()
        let again = VisorServer(port: ServerTestCase.freePort())
        defer { again.stop() }
        again.loadSessions()
        #expect(try fallback(again) == nil, "after a restart")
        #expect(again.session("label")?.info.reportedModel == "claude-opus-5-6")
    }

    /// Each alias is the model it stands for, and each older version itself,
    /// from a server that says which (`resolved`) and one that doesn't yet.
    @Test func aNewerVersionIsNeverTakenForAnOlderOne() throws {
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        var catalog = try catalog(server)
        #expect(catalog.models.count == 12)
        for older in [false, true] {
            if older { for index in catalog.models.indices { catalog.models[index].resolved = nil } }
            for (id, title) in [("claude-opus-5-6", "Opus 5.6"), ("claude-opus-5-6[1m]", "Opus 5.6"), ("claude-sonnet-5-6", "Sonnet 5.6"),
                                ("claude-fable-5-2", "Fable 5.2"), ("claude-haiku-5-5", "Haiku 5.5"), ("claude-opus-5-5", "Opus 5.5"),
                                ("claude-opus-5", "Opus 5"), ("claude-opus-5-20250901", "Opus 5"), ("claude-haiku-4-5-20251001", "Haiku 4.5"),
                                ("opus", "Opus 5.6"), ("opus[1m]", "Opus 5.6")] {
                #expect(catalog.title(for: id) == title, "\(id), older server: \(older)")
            }
            #expect(catalog.isChosen("opus", running: "claude-opus-5-6") == true)
            #expect(catalog.isChosen(nil, running: "claude-opus-5-6") == true, "the default")
            #expect(catalog.fallback(from: "opus", to: "claude-opus-5")?.title == "Opus 5", "one it did fall back to")
        }
    }

    /// One the list no longer names is told by its own name.
    @Test func aFallbackToAModelNotListedIsNamed() throws {
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        let catalog = try catalog(server)
        #expect(catalog.fallback(from: "opus", to: "claude-opus-4-1-20250805")?.title == "Opus 4.1")
        #expect(catalog.fallback(from: "opus", to: "something-else") == nil, "can't be told")
    }
}
}

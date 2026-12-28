// A session's chosen model and the one its agent runs, kept apart: a choice
// waits (SessionInfo.modelAsked) until the agent has it or a turn begun
// since ends, one it refuses says why (modelRefused), and the chosen model
// chosen again is asked for again when the session isn't on it.

import AgentProtocol
import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class ModelChoiceTests {
    private var server: VisorServer!
    private var root: URL!
    private let process = DrivenProcess()
    /// The models its wrapper was sent.
    private var sent: [String] = []

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-model-choice-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: ServerTestCase.freePort())
    }

    isolated deinit {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// A session on Opus whose wrapper takes a model live.
    private func session() async -> SessionRecord {
        let record = server.takeDriven(SessionInfo(id: "choice", agent: .claude, cwd: "/tmp", title: "Choice", model: "opus", created: 0), process: process)
        process.wrapperProtocol = 5
        _ = process.attach { [weak self] message in
            if case .model(let change) = message.message { MainActor.assumeIsolated { self?.sent.append(change.model) } }
        }
        await state(busy: false, "claude-opus-5", until: { record.info.reportedModel == "claude-opus-5" })
        return record
    }

    private func choose(_ model: String?, effort: String? = nil) {
        server.perform(.settings(session: "choice", model: model, effort: effort), from: nil)
    }

    private func state(busy: Bool, _ model: String, until: @MainActor () -> Bool) async {
        process.take(.with { $0.state = .with { $0.busy = busy; $0.model = model } })
        await wait(until)
    }

    private func wait(_ until: @MainActor () -> Bool) async {
        for _ in 0..<300 where !until() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aChoiceWaitsUntilTheAgentSaysItHasIt() async {
        let record = await session()
        choose("sonnet")
        #expect(sent == ["sonnet"])
        #expect(record.info.model == "sonnet" && record.info.reportedModel == "claude-opus-5")
        #expect(record.info.modelAsked == true)
        choose("sonnet")
        #expect(sent == ["sonnet"], "still on its way: not asked for twice")
        await state(busy: false, "sonnet", until: { record.info.modelAsked == nil })
        #expect(record.info.modelAsked == nil, "the agent has it")
        choose("sonnet")
        #expect(sent == ["sonnet"], "nothing to change")
    }

    @Test func aTurnEndingOnAnotherModelSettlesTheChoiceAndItCanBeAskedForAgain() async {
        let record = await session()
        // Chosen mid-turn: that turn's end says nothing of it.
        await state(busy: true, "claude-opus-5", until: { record.info.busy })
        choose("sonnet")
        await state(busy: false, "claude-opus-5", until: { !record.info.busy })
        #expect(record.info.modelAsked == true)
        // The next turn runs on the old one all the same.
        await state(busy: true, "claude-opus-5", until: { record.info.busy })
        #expect(record.info.modelAsked == true)
        await state(busy: false, "claude-opus-5", until: { !record.info.busy })
        #expect(record.info.modelAsked == nil, "settled: it runs on another")
        choose("sonnet")
        #expect(sent == ["sonnet", "sonnet"], "chosen again, asked for again")
        #expect(record.info.modelAsked == true)
    }

    @Test func aRefusedModelSaysWhyUntilAnotherIsChosen() async {
        let record = await session()
        choose("sonnet")
        choose("haiku")
        process.take(.with { $0.modelRefused = .with { $0.model = "sonnet"; $0.reason = "not this one" } })
        process.take(.with { $0.modelRefused = .with { $0.model = "haiku"; $0.reason = "no access" } })
        await wait { record.info.modelRefused != nil }
        #expect(record.info.modelRefused == "no access", "the latest choice's")
        #expect(record.info.modelAsked == nil)
        #expect(SessionInfo(json: record.info.json)?.modelRefused == "no access", "clients are told")
        choose("haiku")
        #expect(sent == ["sonnet", "haiku", "haiku"])
        #expect(record.info.modelRefused == nil && record.info.modelAsked == true)
        choose("opus")
        await state(busy: false, "opus", until: { record.info.modelAsked == nil })
        #expect(record.info.modelAsked == nil && record.info.modelRefused == nil)
    }
}
}

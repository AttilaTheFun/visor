// The models a server just started offers: the ones its agents last
// answered with, kept over the launch, and asked for again as soon as the
// Sessions container takes sessions, since it couldn't answer before. A
// server updated on 28 Dec 2026 showed a build's fixed names instead.

import Foundation
import Synchronization
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

extension ServerTests {
@Suite @MainActor final class ModelsAfterStartTests {
    /// The Sessions container, its state the test's to set.
    private final class StartingContainer: SessionsContainer {
        let state = Mutex(ContainerState.starting)
        let asked = Mutex(0)

        func status() async -> ContainerStatus { ContainerStatus(state: state.withLock { $0 }, enabled: true, canRun: true) }
        func start() async -> ContainerStatus { await status() }
        func stop() async -> ContainerStatus { await status() }
        func restart() async -> ContainerStatus { await status() }
        var sharedFolders: [String] { [ServerTestCase.noSessions] }
        var shares: [SharedFolder] { [SharedFolder(host: ServerTestCase.noSessions, guest: ServerTestCase.noSessions)] }
        func startAgent(_ agent: ContainerAgent) async throws -> any ContainerAgentRun { throw CancellationError() }
        func settingsChanged(_ settings: ServerSettings) {}
        func loopbackPortIsFree(_ port: Int) -> Bool { true }

        func run(_ command: ContainerCommand) async throws -> ContainerCommandOutput {
            asked.withLock { $0 += 1 }
            let answer = #"{"type":"control_response","response":{"subtype":"success","request_id":"visor-models","response":{"models":["#
                + #"{"value":"default","resolvedModel":"claude-next-7"},{"value":"next","displayName":"Next 7","resolvedModel":"claude-next-7"}]}}}"#
            return ContainerCommandOutput(status: 0, text: answer, stopped: false)
        }
    }

    private let root: URL

    init() throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-models-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        forget()
    }

    isolated deinit {
        forget()
        try? FileManager.default.removeItem(at: root)
    }

    /// As in a new process: nothing answered yet.
    private func forget() {
        ClaudeHarness.asked.withLock { $0 = ClaudeHarness.Asked() }
        CodexHarness.asked.withLock { $0 = nil }
    }

    private func claude(_ server: VisorServer) -> [String] {
        server.catalogs().first { $0.agent == .claude }?.models.map(\.title) ?? []
    }

    private func eventually(_ seconds: Double = 5, _ done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        return done()
    }

    @Test func theModelsAreAskedForOnceTheContainerIsUpAndKeptOverALaunch() async throws {
        let container = StartingContainer()
        let server = VisorServer(port: ServerTestCase.freePort())
        var settings = ContainerSettings()
        settings.enabled = true
        server.settings.container = settings
        server.sessionsContainer = container
        #expect(!claude(server).contains("Next 7"))

        // Launched while the container starts: not asked there yet.
        server.keepModelsFresh()
        try await Task.sleep(for: .milliseconds(500))
        #expect(container.asked.withLock { $0 } == 0)

        // Up: asked at once.
        container.state.withLock { $0 = .running }
        server.resumeHeldContainerSessions(in: .sessions)
        #expect(await eventually { self.claude(server) == ["Next 7"] }, "\(claude(server))")
        server.stop()

        // The next launch, before its container can answer.
        forget()
        let next = VisorServer(port: ServerTestCase.freePort())
        defer { next.stop() }
        #expect(claude(next) == ["Next 7"], "the last answer, not the build's list: \(claude(next))")
        #expect(next.catalogs().first { $0.agent == .claude }?.defaultModel == "next")
    }

    /// The container up while the agents are still being asked (one of them
    /// slow to answer): asked again right after, not ten seconds later.
    @Test func aContainerUpDuringAnAskIsAskedRightAfter() async throws {
        let container = StartingContainer()
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        var settings = ContainerSettings()
        settings.enabled = true
        server.settings.container = settings
        server.sessionsContainer = container
        let slow = Mutex(true)
        server.askCodexModels = {
            while slow.withLock({ $0 }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            return .unchanged
        }
        server.keepModelsFresh()
        #expect(await eventually { server.modelsBeingAsked })
        try await Task.sleep(for: .milliseconds(200))
        container.state.withLock { $0 = .running }
        server.resumeHeldContainerSessions(in: .sessions)
        try await Task.sleep(for: .milliseconds(100))
        #expect(container.asked.withLock { $0 } == 0, "one ask at a time")
        slow.withLock { $0 = false }
        #expect(await eventually { self.claude(server) == ["Next 7"] }, "\(claude(server))")
    }

    /// Without an answer, asked again in seconds, then less often; with
    /// one, in a few minutes the first time and in hours after.
    @Test func noAnswerIsAskedForAgainSoon() {
        #expect(VisorServer.modelsWait(unanswered: 1, soon: true) == .seconds(10))
        let waits = (1...40).map { VisorServer.modelsWait(unanswered: $0, soon: false) }
        #expect(zip(waits, waits.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(waits.last == .seconds(1800), "and no less often than that")
        #expect(VisorServer.modelsWait(unanswered: 0, soon: true) == .seconds(300))
        #expect(VisorServer.modelsWait(unanswered: 0, soon: false) == .seconds(6 * 3600))
    }
}
}

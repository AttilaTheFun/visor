// Containers only means no Claude Code of this Mac's own
// (VisorServer+ContainerClaude): while the Sessions container is on, the
// server's own `claude -p` runs there (a fake container here), with the
// container's Claude folder on Sessions; with it off, here as before.

import Foundation
import Synchronization
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

extension ServerTests {
@Suite @MainActor final class ContainerClaudeTests {
    final class CommandContainer: SessionsContainer {
        let ran = Mutex<[ContainerCommand]>([])
        let state: ContainerState
        let answer: String
        /// Sessions' folder on the host (a test's), where it isn't the guest's.
        let host: String?
        /// What `claude auth status` answers, if it's asked.
        let authStatus: String

        init(state: ContainerState, answer: String, host: String? = nil, authStatus: String = #"{"loggedIn": false}"#) {
            self.state = state
            self.answer = answer
            self.host = host
            self.authStatus = authStatus
        }

        func status() async -> ContainerStatus { ContainerStatus(state: state, enabled: true, canRun: true) }
        func start() async -> ContainerStatus { await status() }
        func stop() async -> ContainerStatus { await status() }
        func restart() async -> ContainerStatus { await status() }
        var sharedFolders: [String] { ["/Volumes/Sessions"] }
        var shares: [SharedFolder] { [SharedFolder(host: host ?? "/Volumes/Sessions", guest: "/Volumes/Sessions")] }
        func startAgent(_ agent: ContainerAgent) async throws -> any ContainerAgentRun { throw CancellationError() }
        func settingsChanged(_ settings: ServerSettings) {}
        func loopbackPortIsFree(_ port: Int) -> Bool { true }

        func run(_ command: ContainerCommand) async throws -> ContainerCommandOutput {
            ran.withLock { $0.append(command) }
            if command.arguments == ["claude", "auth", "status"] {
                return ContainerCommandOutput(status: authStatus.contains("true") ? 0 : 1, text: authStatus, stopped: false)
            }
            return ContainerCommandOutput(status: 0, text: answer, stopped: false)
        }
    }

    private var server: VisorServer!
    private var root: URL!

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-container-claude-tests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        // An old shared Claude token kept, as on a server upgraded from
        // before the container signed in by itself: agent-proxy puts it in
        // the placeholder's place until then.
        VisorServer.secrets.set(VisorServer.claudeCredentialKey, "sk-ant-oat01-stand-in")
        server = VisorServer(port: ServerTestCase.freePort())
    }

    isolated deinit {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func turnOn(_ on: Bool) {
        var container = server.settings.container ?? ContainerSettings()
        container.enabled = on
        server.settings.container = container
    }

    static let models = #"{"type":"control_response","response":{"subtype":"success","request_id":"visor-models","response":{"models":[]}}}"#

    @Test func theModelsAreAskedOfTheContainerWhileItsOnAndRunning() async {
        let container = CommandContainer(state: .running, answer: "noise\n" + Self.models + "\n")
        server.sessionsContainer = container
        turnOn(true)
        #expect(server.claudeRunsInContainer)
        _ = await server.refreshClaudeModels()
        let ran = container.ran.withLock { $0 }
        #expect(ran.count == 1)
        #expect(ran.first?.arguments == ["claude", "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"])
        // Its Claude folder on Sessions, and the credential agent-proxy's:
        // a placeholder, and the proxy's authorities trusted.
        #expect(ran.first?.environment == ["CLAUDE_CONFIG_DIR": "/Volumes/Sessions/.claude", "CLAUDE_CODE_OAUTH_TOKEN": "visor-agent-proxy",
                                           "GH_TOKEN": "visor-agent-proxy", "NODE_EXTRA_CA_CERTS": "/opt/visor/trust/agent-proxy-ca.pem"])
        #expect(ran.first.map { String(decoding: $0.input ?? Data(), as: UTF8.self) }?.contains(#""subtype":"initialize""#) == true)
        #expect(ran.first?.answered(Self.models) == true, "it's ended once it has answered")
        #expect(ran.first?.answered("noise") == false)
    }

    /// Until the container is signed in by itself, its Claude has the
    /// credential's placeholder (agent-proxy puts its own on the requests);
    /// signed in (its credentials file on Sessions, and `claude auth
    /// status` there saying so), none: it sends its own. Asked without the
    /// placeholder, held a minute; nil in Settings while it's stopped.
    @Test func thePlaceholderGoesOnceTheContainerIsSignedIn() async throws {
        let sessions = root.appendingPathComponent("Sessions")
        try FileManager.default.createDirectory(at: sessions.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let container = CommandContainer(state: .running, answer: "", host: sessions.path, authStatus: #"{"loggedIn": true}"#)
        server.sessionsContainer = container
        turnOn(true)
        // No credentials file yet: the placeholder, whatever it says.
        #expect(server.containerClaudeEnvironment()?["CLAUDE_CODE_OAUTH_TOKEN"] == "visor-agent-proxy")
        #expect(await server.containerSignedInForStart() == false)
        #expect(server.containerClaudeEnvironment()?["CLAUDE_CODE_OAUTH_TOKEN"] == "visor-agent-proxy")
        // Signed in: its credentials there, and asked again (as /login does).
        try Data("{}".utf8).write(to: sessions.appendingPathComponent(".claude/.credentials.json"))
        #expect(await server.checkContainerClaudeSignIn(force: true) == true)
        let asked = try #require(container.ran.withLock { $0 }.last)
        #expect(asked.arguments == ["claude", "auth", "status"])
        #expect(asked.environment["CLAUDE_CODE_OAUTH_TOKEN"] == nil, "asked without the placeholder")
        #expect(server.containerClaudeEnvironment()?["CLAUDE_CODE_OAUTH_TOKEN"] == nil, "its own sign-in now")
        #expect(VisorServer.containerClaudeEnvironment(sessions: "/Volumes/Sessions", signedIn: true)["CLAUDE_CODE_OAUTH_TOKEN"] == nil)
        let status = await server.containerStatus({ await $0.status() })
        #expect(status.claudeSignedIn == true && status.json["claudeSignedIn"].bool == true)
        let count = container.ran.withLock { $0 }.count
        _ = await server.containerStatus({ await $0.status() })
        #expect(container.ran.withLock { $0 }.count == count, "held a minute")
        // Its credentials gone: the placeholder again.
        try FileManager.default.removeItem(at: sessions.appendingPathComponent(".claude/.credentials.json"))
        #expect(server.containerClaudeEnvironment()?["CLAUDE_CODE_OAUTH_TOKEN"] == "visor-agent-proxy")

        let stopped = CommandContainer(state: .stopped, answer: "", host: sessions.path)
        server.sessionsContainer = stopped
        #expect(await server.containerStatus({ await $0.status() }).claudeSignedIn == nil, "unknown while it's stopped")
        #expect(stopped.ran.withLock { $0 }.isEmpty, "never started for it")
    }

    /// Signed out in the container (`claude auth status` says not): the
    /// placeholder stays, its credentials file there or not.
    @Test func notSignedInKeepsThePlaceholder() async throws {
        let sessions = root.appendingPathComponent("Sessions")
        try FileManager.default.createDirectory(at: sessions.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: sessions.appendingPathComponent(".claude/.credentials.json"))
        server.sessionsContainer = CommandContainer(state: .running, answer: "", host: sessions.path)
        turnOn(true)
        #expect(await server.containerSignedInForStart() == false)
        #expect(server.containerClaudeEnvironment()?["CLAUDE_CODE_OAUTH_TOKEN"] == "visor-agent-proxy")
        #expect(await server.containerStatus({ await $0.status() }).claudeSignedIn == false)
    }

    /// No old shared token kept (removed in Settings, or never set): no
    /// placeholder, signed in or not, as agent-proxy has nothing to put in
    /// its place; the sign-in isn't asked for it.
    @Test func noOldTokenNoPlaceholder() async throws {
        VisorServer.secrets.set(VisorServer.claudeCredentialKey, nil)
        let sessions = root.appendingPathComponent("Sessions")
        try FileManager.default.createDirectory(at: sessions.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        server.sessionsContainer = CommandContainer(state: .running, answer: "", host: sessions.path)
        turnOn(true)
        #expect(!server.hasClaudeCredential)
        #expect(server.containerClaudeEnvironment()?["CLAUDE_CODE_OAUTH_TOKEN"] == nil)
    }

    /// What `claude auth status` says: its JSON's `loggedIn`, else its exit status.
    @Test func whatAuthStatusSays() {
        #expect(VisorServer.claudeSignedIn(status: 0, printed: #"{"loggedIn": true}"#))
        #expect(!VisorServer.claudeSignedIn(status: 1, printed: #"{"loggedIn": false, "authMethod": "none"}"#))
        #expect(!VisorServer.claudeSignedIn(status: 0, printed: #"noise {"loggedIn": false} noise"#))
        #expect(!VisorServer.claudeSignedIn(status: 1, printed: "Not logged in"))
        #expect(VisorServer.claudeSignedIn(status: 0, printed: ""))
    }

    @Test func aStoppedContainerIsntStartedForTheModels() async {
        let container = CommandContainer(state: .stopped, answer: "")
        server.sessionsContainer = container
        turnOn(true)
        #expect(await server.refreshClaudeModels() == .unanswered, "to be asked again once it runs")
        #expect(container.ran.withLock { $0 }.isEmpty)
    }

    @Test func superCompactCallsGoToTheContainerWhileItsOn() async throws {
        let answer = #"{"type":"result","subtype":"success","is_error":false,"result":"the handoff"}"#
        let container = CommandContainer(state: .stopped, answer: answer)
        server.sessionsContainer = container
        turnOn(false)
        #expect(server.superCompactCaller() == nil, "off: claude runs here, as before")
        turnOn(true)
        #expect(server.superCompactProgram() == "claude")
        let caller = try #require(server.superCompactCaller())
        let outcome = await SuperCompaction.call(tool: "claude", model: "haiku", prompt: "the chunk", in: root, limit: .seconds(30),
                                                 stop: SuperCompaction.Stop(), caller: caller)
        #expect(try outcome.get() == "the handoff")
        let ran = try #require(container.ran.withLock { $0 }.first)
        #expect(ran.arguments.first == "claude")
        #expect(Array(ran.arguments.dropFirst()) == SuperCompaction.arguments(model: "haiku"))
        #expect(ran.input == Data("the chunk".utf8))
        #expect(ran.environment["CLAUDE_CONFIG_DIR"] == "/Volumes/Sessions/.claude")
    }
}
}

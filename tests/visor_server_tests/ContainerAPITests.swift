// The Sessions container over REST (VisorServer+Container): `GET
// /api/container` and `POST /api/container/start|stop|restart`, each an admin's,
// answered by the engine the binary gave (a fake here), or "off" where
// there's none; and turning the container on giving agent-proxy a free
// relay port where it has none, never Shireworks' 7499.

import Foundation
import Synchronization
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

extension ServerTests {
@Suite @MainActor final class ContainerAPITests {
    final class FakeEngine: SessionsContainer {
        let calls = Mutex<[String]>([])
        let told = Mutex<[ServerSettings]>([])
        let taken: Set<Int>

        init(taken: Set<Int> = []) { self.taken = taken }

        func status() async -> ContainerStatus {
            calls.withLock { $0.append("status") }
            return ContainerStatus(state: .stopped, enabled: true, canRun: true, cpus: 8, memoryGiB: 12, idleMinutes: 30, relayPort: 7438)
        }

        func start() async -> ContainerStatus {
            calls.withLock { $0.append("start") }
            return ContainerStatus(state: .noEgress, enabled: true, canRun: true, egress: "relay-client check ended 1",
                                   errors: ["no egress"])
        }

        func stop() async -> ContainerStatus {
            calls.withLock { $0.append("stop") }
            return ContainerStatus(state: .stopped, enabled: true, canRun: true)
        }

        func restart() async -> ContainerStatus {
            calls.withLock { $0.append("restart") }
            return ContainerStatus(state: .running, enabled: true, canRun: true)
        }

        var sharedFolders: [String] { ["/Volumes/Sessions"] }

        func startAgent(_ agent: ContainerAgent) async throws -> any ContainerAgentRun {
            throw CancellationError()
        }

        func settingsChanged(_ settings: ServerSettings) { told.withLock { $0.append(settings) } }

        func loopbackPortIsFree(_ port: Int) -> Bool { !taken.contains(port) }
    }

    private var server: VisorServer!
    private var root: URL!

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-container-api-tests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: ServerTestCase.freePort())
        server.password = "pw"
    }

    isolated deinit {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func call(_ method: String, _ path: String, bearer: String? = "pw", body: String = "") async -> HTTPResponse {
        var headers: [String: String] = [:]
        if let bearer { headers["authorization"] = "Bearer " + bearer }
        let request = HTTPRequest(method: method, path: path, headers: headers, body: body, trusted: false)
        return await withCheckedContinuation { done in
            server.route(request) { done.resume(returning: $0) }
        }
    }

    private func status(_ response: HTTPResponse) -> ContainerStatus? {
        parseJSON(response.body).flatMap(ContainerStatus.init(json:))
    }

    @Test func withoutAnEngineItsOffAndSaysWhy() async throws {
        let read = try #require(status(await call("GET", "/api/container")))
        #expect(read.state == .off && !read.canRun)
        #expect(read.errors == [VisorServer.noContainerEngine])
        #expect(status(await call("POST", "/api/container/start"))?.state == .off)
    }

    @Test func itsAnAdminsCall() async throws {
        server.sessionsContainer = FakeEngine()
        #expect(await call("GET", "/api/container", bearer: nil).status == 401)
        #expect(await call("POST", "/api/container/start", bearer: "wrong").status == 401)
    }

    @Test func theEngineAnswersStatusStartStopAndRestart() async throws {
        let engine = FakeEngine()
        server.sessionsContainer = engine
        let read = try #require(status(await call("GET", "/api/container")))
        #expect(read.state == .stopped && read.cpus == 8 && read.memoryGiB == 12 && read.relayPort == 7438)
        let started = try #require(status(await call("POST", "/api/container/start")))
        #expect(started.state == .noEgress && started.egress == "relay-client check ended 1" && started.errors == ["no egress"])
        #expect(status(await call("POST", "/api/container/stop"))?.state == .stopped)
        #expect(status(await call("POST", "/api/container/restart"))?.state == .running)
        #expect(engine.calls.withLock { $0 } == ["status", "start", "stop", "restart"])
        #expect(await call("GET", "/api/container/start").status == 404)
        #expect(await call("POST", "/api/container/reboot").status == 404)
    }

    /// The Claude credential (Settings › Sessions Container): an admin's to
    /// set and remove, kept as agent-proxy's secret once its shape is a
    /// setup-token's, its presence alone in every answer, never itself.
    @Test func theClaudeCredentialIsKeptAndNeverAnswered() async throws {
        server.sessionsContainer = FakeEngine()
        let key = "agent-proxy/claude/oauth-token"
        #expect(status(await call("GET", "/api/container"))?.claudeCredential == false)
        let refused = await call("POST", "/api/container/claude", body: #"{"text":"sk-live-not-one"}"#)
        #expect(refused.status == 400 && refused.body.contains("sk-ant-oat"), "\(refused.body)")
        #expect(VisorServer.secrets.get(key) == nil, "nothing kept")
        let token = "sk-ant-oat01-" + String(repeating: "Ab3_", count: 24)
        #expect(await call("POST", "/api/container/claude", bearer: "wrong", body: "{\"text\":\"\(token)\"}").status == 401)
        #expect(VisorServer.secrets.get(key) == nil)
        let kept = await call("POST", "/api/container/claude", body: "{\"text\":\" \(token)\\n\"}")
        #expect(kept.status == 200 && status(kept)?.claudeCredential == true, "\(kept.body)")
        #expect(!kept.body.contains(token) && !kept.body.contains("sk-ant"), "never answered")
        #expect(VisorServer.secrets.get(key) == token, "kept trimmed, as agent-proxy's")
        let read = await call("GET", "/api/container")
        #expect(status(read)?.claudeCredential == true && !read.body.contains("sk-ant"))
        let out = await call("DELETE", "/api/container/claude")
        #expect(out.status == 200 && status(out)?.claudeCredential == false)
        #expect(VisorServer.secrets.get(key) == nil, "Sign Out removes it")
    }

    /// Several accounts (0.73): each kept under its name (`default` the
    /// legacy one), the active one chosen, failover set, each removed; every
    /// answer names them and says how each stands (from agent-proxy's
    /// report), never a token, and no token is logged. Made-up tokens.
    @Test func claudeAccountsAreNamedChosenAndNeverAnswered() async throws {
        server.sessionsContainer = FakeEngine()
        let logged = Mutex<[String]>([])
        var platform = ServerPlatform.current
        platform.log = { line in logged.withLock { $0.append(line) } }
        ServerPlatform.current = platform
        let legacy = "sk-ant-oat01-" + String(repeating: "fakeLegacy", count: 6)
        let work = "sk-ant-oat01-" + String(repeating: "fakeWork__", count: 6)
        let first = await call("POST", "/api/container/claude", body: "{\"text\":\"\(legacy)\"}")
        #expect(first.status == 200, "\(first.body)")
        #expect(VisorServer.secrets.get("agent-proxy/claude/oauth-token") == legacy, "{text}: the legacy one, as before")
        #expect(status(first)?.claudeAccounts == [ClaudeAccountStatus(name: "default", active: true)])
        #expect(await call("POST", "/api/container/claude", body: "{\"name\":\"no/slash\",\"token\":\"\(work)\"}").status == 400)
        #expect(await call("POST", "/api/container/claude", body: #"{"name":"work","token":"sk-live-not-one"}"#).status == 400)
        let second = await call("POST", "/api/container/claude", body: "{\"name\":\"work\",\"token\":\" \(work)\\n\"}")
        #expect(second.status == 200, "\(second.body)")
        #expect(VisorServer.secrets.get("agent-proxy/claude/oauth-token/work") == work)
        let two = try #require(status(second))
        #expect(two.claudeAccounts?.map(\.name) == ["default", "work"] && two.claudeAccounts?.first?.active == true)
        #expect(two.claudeFailover == true, "on by default")
        // agent-proxy's report: default at its limit, work in use.
        let until = Date().timeIntervalSince1970.rounded() + 3600
        ClaudeAccountsReport(using: "work", marks: ["default": .init(state: .limited, until: until)]).write(to: VisorServer.claudeReportURL)
        let read = try #require(status(await call("GET", "/api/container")))
        #expect(read.claudeAccounts == [ClaudeAccountStatus(name: "default", active: true, state: .limited, until: until),
                                        ClaudeAccountStatus(name: "work", inUse: true)])
        // Choosing: work active, failover off; one not kept refused.
        #expect(await call("POST", "/api/container/claude/settings", body: #"{"active":"nobody"}"#).status == 400)
        let chosen = try #require(status(await call("POST", "/api/container/claude/settings", body: #"{"active":"work","failover":false}"#)))
        #expect(chosen.claudeAccounts?.map(\.active) == [false, true] && chosen.claudeFailover == false)
        #expect(ClaudeAccounts.kept(in: VisorServer.secrets) == ClaudeAccounts(names: ["work"], active: "work", failover: false))
        // Every answer without a token.
        let answer = await call("GET", "/api/container")
        #expect(!answer.body.contains(legacy) && !answer.body.contains(work) && !answer.body.contains("sk-ant"), "\(answer.body)")
        // Removed: work by its path, default by its name; the choice goes with it.
        let removed = try #require(status(await call("DELETE", "/api/container/claude/work")))
        #expect(removed.claudeAccounts?.map(\.name) == ["default"] && removed.claudeAccounts?.first?.active == true)
        #expect(VisorServer.secrets.get("agent-proxy/claude/oauth-token/work") == nil)
        #expect(ClaudeAccounts.kept(in: VisorServer.secrets).active == nil)
        let none = try #require(status(await call("DELETE", "/api/container/claude", body: #"{"name":"default"}"#)))
        #expect(none.claudeCredential == false && none.claudeAccounts == [])
        #expect(!logged.withLock { $0 }.contains { $0.contains(legacy) || $0.contains(work) || $0.contains("sk-ant") }, "never logged")
        TestPlatform.install()
    }

    @Test func withoutAnEngineTheCredentialIsSaidToo() async throws {
        #expect(status(await call("GET", "/api/container"))?.claudeCredential == false)
        VisorServer.secrets.set("agent-proxy/claude/oauth-token", "sk-ant-oat01-kept")
        #expect(status(await call("GET", "/api/container"))?.claudeCredential == true)
    }

    @Test func turningItOnGivesAgentProxyARelayPort() async throws {
        let engine = FakeEngine()
        server.sessionsContainer = engine
        #expect(server.settings.agentProxy?.relayPort == nil, "off: none given")
        #expect(server.apply(ServerControlsChange(containerEnabled: true)) == nil)
        #expect(server.settings.container?.enabled == true)
        #expect(server.settings.agentProxy?.relayPort == RelayPortChoice.preferred)
        #expect(ServerSettings.kept(at: VisorServer.settingsURL).agentProxy?.relayPort == RelayPortChoice.preferred, "kept")
        #expect(engine.told.withLock { $0.last?.agentProxy?.relayPort } == RelayPortChoice.preferred, "the engine told")
        // Off and on again: the port stays as it was.
        _ = server.apply(ServerControlsChange(containerEnabled: false))
        _ = server.apply(ServerControlsChange(containerEnabled: true))
        #expect(server.settings.agentProxy?.relayPort == RelayPortChoice.preferred)
    }

    @Test func aPortSetAlreadyIsKept() async throws {
        var proxy = AgentProxySettings()
        proxy.relayPort = 7471
        server.settings.agentProxy = proxy
        server.sessionsContainer = FakeEngine()
        _ = server.apply(ServerControlsChange(containerEnabled: true))
        #expect(server.settings.agentProxy?.relayPort == 7471)
    }

    @Test func aTakenPortIsPassedOverAndShireworksNeverTaken() async throws {
        server.sessionsContainer = FakeEngine(taken: Set([7438] + Array(7440...7498)))
        var proxy = AgentProxySettings()
        proxy.mcp = AgentProxySettings.MCP()
        server.settings.agentProxy = proxy
        _ = server.apply(ServerControlsChange(containerEnabled: true))
        #expect(server.settings.agentProxy?.relayPort == 7500, "7499 is Shireworks'")
        #expect(server.settings.agentProxy?.mcp?.port == 7439, "the rest of agent-proxy's as it was")
    }

    @Test func theChoiceAvoidsVisorsPortsAndShireworks() {
        #expect(RelayPortChoice.choose { _ in true } == 7438)
        #expect(RelayPortChoice.choose { $0 != 7438 } == 7440)
        #expect(RelayPortChoice.choose { $0 == 7499 || $0 == 7433 || $0 == 7439 } == nil)
        #expect(RelayPortChoice.choose(alsoAvoided: [7438]) { _ in true } == 7440, "the MCP pass-through's, moved there")
    }
}
}

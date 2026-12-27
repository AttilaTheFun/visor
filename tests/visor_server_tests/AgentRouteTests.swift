// Agents started by another way (OpenRouter's Ori): named on the wire and
// in the store beside their own kind, offered only where installed, and
// started as agent_protocol names them.

import Foundation
import Synchronization
import Testing
import VisorAgent
@testable import VisorProtocol
@testable import VisorServer
import VisorSystem

/// Starts nothing: each start is recorded.
private final class RouteHosting: AgentHosting {
    let program: String
    let starts = Mutex<[WrapperStart]>([])
    let over = Mutex(false)

    init(program: String) { self.program = program }

    @MainActor func startWrapper(_ start: WrapperStart) throws -> Int32 {
        starts.withLock { $0.append(start) }
        return 2_147_480_555
    }

    func wrapperEnded(_ pid: Int32) -> Int32? { over.withLock { $0 } ? 0 : nil }
}

/// A dial-in session's process as the server holds it (VisorDriver's
/// DrivenProcess in the app).
@MainActor
private final class WrapperStream: AgentProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = true
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }

    init() { (events, _) = AsyncStream.makeStream() }

    func send(_ text: String) throws {}
    func start() throws {}
    func interrupt() {}
    func stop() {}
    func end(within deadline: Duration) async {}
}

extension ServerTests {
@Suite @MainActor final class AgentRouteTests {
    private var server: VisorServer!
    private var root: URL!
    private var hosting: RouteHosting!

    init() throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-routes-" + UUID().uuidString)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        let helpers = root.appendingPathComponent("Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        _ = FileManager.default.createFile(atPath: helpers.appendingPathComponent("agent-wrapper").path, contents: Data("#!/bin/sh\n".utf8),
                                           attributes: [.posixPermissions: 0o755])
        hosting = RouteHosting(program: helpers.appendingPathComponent("visor-agent-host").path)
        ServerPlatform.current.agentHosts = hosting
        server = VisorServer(port: ServerTestCase.freePort())
        server.drivenProcess = { _ in WrapperStream() }
        server.nativeWrappers.driverURL = "unix:///tmp/visor-routes-test.sock"
        server.agentRoutes = { harness in
            harness.kind == .claude ? [AgentRouteCatalog(route: .ori, models: [AgentModel(id: "anthropic/sonnet", title: "Sonnet", efforts: [])], defaultModel: "anthropic/sonnet")] : []
        }
    }

    isolated deinit {
        server.stop()
        hosting.over.withLock { $0 = true }
        ServerPlatform.current.agentHosts = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func session(_ agent: AgentKind, route: AgentRoute?) -> SessionRecord {
        var info = SessionInfo(id: "routed-\(agent.rawValue)", agent: agent, cwd: root.path, title: "", created: 0)
        info.route = route
        let record = SessionRecord(info: info, process: IdleProcess(agent: agent, cwd: root.path, skipPermissions: true, resume: "conv-1"), entries: [])
        record.refreshResume()
        server.sessions.append(record)
        return record
    }

    @Test func aRouteIsNamedBesideItsAgent() throws {
        #expect(AgentRoute.ori.title(of: .claude) == "Ori Claude" && AgentRoute.ori.title(of: .codex) == "Ori Codex")
        #expect(AgentRoute.family(of: "ori-codex") == (.codex, .ori) && AgentRoute.family(of: "ori-claude") == (.claude, .ori))
        #expect(AgentRoute.family(of: "codex") == (.codex, nil) && AgentRoute.family(of: "echo") == (.claude, nil))
        var info = SessionInfo(id: "a", agent: .codex, cwd: "/w", title: "", created: 1)
        #expect(info.json["route"].string == nil && info.agentTitle == "Codex")
        info.route = .ori
        // An older client reads the agent, which is still Codex.
        #expect(info.json["agent"].string == "codex" && SessionInfo(json: info.json)?.route == .ori)
        #expect(try JSONDecoder().decode(SessionInfo.self, from: JSONEncoder().encode(info)).route == .ori, "kept in the store")
    }

    @Test func aRoutesModelsAreBesideTheAgentsOwn() throws {
        let catalogs = server.catalogs()
        #expect(catalogs.map(\.agent) == [.claude, .codex], "one catalog an agent, for a client that knows no routes")
        let claude = try #require(AgentCatalog(json: catalogs[0].json))
        #expect(claude.by(.ori).models.map(\.id) == ["anthropic/sonnet"] && claude.by(.ori).defaultModel == "anthropic/sonnet")
        #expect(claude.by(nil).models == catalogs[0].models && catalogs[1].routes.isEmpty)
        #expect(!catalogs[1].by(.ori).available)
    }

    /// What New Session's picker offers, and how it names them.
    @Test func aRouteIsOfferedAfterItsAgent() {
        let choices = AgentCatalog.choices(in: server.catalogs().map { var installed = $0; installed.available = true; return installed })
        #expect(choices == [AgentChoice(.claude), AgentChoice(.claude, by: .ori), AgentChoice(.codex)])
        #expect(choices.map { $0.title(among: choices) } == ["Claude", "Ori Claude", "Codex"])
        #expect(AgentChoice(.claude).title(among: [AgentChoice(.claude), AgentChoice(.codex)]) == "Claude Code")
        #expect(AgentCatalog.choices(in: []) == [AgentChoice(.claude), AgentChoice(.codex)], "a computer that hasn't said yet")
    }

    @Test func aSessionStartsByItsRoute() throws {
        let record = session(.claude, route: .ori)
        #expect(record.displayName == "Ori Claude")
        #expect(record.info.resumeCommand?.hasSuffix("&& ori claude -- --resume conv-1") == true, "\(record.info.resumeCommand ?? "none")")
        #expect(server.startsNativeAgent(record))
        let start = try #require(hosting.starts.withLock { $0.first })
        let job = try #require(try JSONSerialization.jsonObject(with: Data((start.environment["AGENT_JOB"] ?? "").utf8)) as? [String: Any])
        #expect(job["harness"] as? String == "ori-claude")
    }

    /// Where it isn't installed, nothing starts: never the plain agent
    /// instead, on another account.
    @Test func aRouteNotInstalledStartsNothing() {
        let record = session(.codex, route: .ori)
        _ = server.startsNativeAgent(record)
        #expect(hosting.starts.withLock { $0.isEmpty })
        #expect(record.notice?.contains("Ori Codex can't start on this computer") == true, "\(record.notice ?? "nothing said")")
        #expect(server.routeRefusal(.ori, for: .codex)?.contains("Ori Codex can't start") == true)
        #expect(server.routeRefusal(.ori, for: .claude) == nil && server.routeRefusal(nil, for: .codex) == nil)
        #expect(server.routeRefusal(AgentRoute(rawValue: "later"), for: .claude) != nil)
    }

    /// Its program removed since: the session and its conversation stay,
    /// it says why it can't start, and starts again once it's back.
    @Test func aSessionWhoseRouteIsRemovedWaitsForIt() {
        let installed = server.agentRoutes
        let record = session(.claude, route: .ori)
        server.agentRoutes = { _ in [] }
        #expect(AgentCatalog.choices(in: server.catalogs()).allSatisfy { $0.route == nil }, "offered no more")
        _ = server.startsNativeAgent(record)
        #expect(hosting.starts.withLock { $0.isEmpty })
        #expect(record.notice?.contains("Ori Claude can't start on this computer") == true, "\(record.notice ?? "nothing said")")
        #expect(server.session(record.info.id) === record && record.info.route == .ori && record.info.resumeCommand?.contains("conv-1") == true)
        server.agentRoutes = installed
        _ = server.startsNativeAgent(record)
        #expect(hosting.starts.withLock { $0.count } == 1)
    }

    @Test func aRoutesPlanIsNotTheAgentsAccount() {
        let record = session(.claude, route: .ori)
        server.handle(.plan("API key", subscription: false), from: record)
        #expect(server.account(for: .claude) == nil)
    }
}
}

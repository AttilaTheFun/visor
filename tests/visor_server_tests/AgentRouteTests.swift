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

    /// Not signed in to OpenRouter: said once, with what to do, and not
    /// started again and again.
    @Test func aRouteNotSignedInSaysWhatToDo() {
        let words = "The agent ended: the harness ended with status 1 (ORI_CLI_OPENROUTER_CREDENTIAL_MISSING): ✗ You're not signed in to OpenRouter yet, and `ori claude` needs a credential."
        let record = session(.claude, route: .ori)
        _ = server.startsNativeAgent(record)
        let agent = NativeWrappers.key(record.move?.agent ?? "")
        server.handle(.failure("The agent ended: the harness ended with status 1: ✗ You're not signed in."), from: record)
        #expect(record.info.agentState != .stopped, "another end is tried again")
        server.handle(.failure(words), from: record)
        #expect(record.info.agentState == .stopped && record.notice?.contains("Run `ori login`") == true, "\(record.notice ?? "nothing said")")
        server.nativeWrapperEnded(agent, status: 1)
        #expect(record.info.agentState == .stopped && hosting.starts.withLock { $0.count } == 1)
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

    /// As the app starts one (`POST /api/sessions`).
    @Test func aSessionStartedOverRESTKeepsItsRoute() throws {
        server.password = "pw"
        let ask = { (id: String, agent: AgentKind) -> HTTPResponse in
            var start = Envelope.start(id: id, agent: agent, cwd: self.root.path, title: "", skipPermissions: true, resume: nil)
            start.route = .ori
            return self.server.route(HTTPRequest(method: "POST", path: "/api/sessions", headers: ["authorization": "Bearer pw"], body: start.encoded()))
        }
        #expect(ask("rest", .claude).status == 200)
        let record = try #require(server.session("rest"))
        #expect(record.info.route == .ori && record.info.title == "Ori Claude 1")
        let refused = ask("none", .codex)
        #expect(refused.status == 400 && refused.body.contains("Ori Codex can't start"))
        #expect(server.session("none") == nil && server.sessions.count == 1)
    }

    /// A move or a restore starts it by its route, and where that isn't
    /// installed keeps it, to wait for it: never as the plain agent.
    @Test func aSessionCarriedHereKeepsItsRoute() throws {
        for (agent, id) in [(AgentKind.claude, "moved"), (.codex, "waits")] {
            var info = SessionInfo(id: "old", agent: agent, cwd: root.path, title: "Moved", created: 0)
            info.route = .ori
            let offer = MigrationOffer(token: "t", from: "Other", session: info, resumeID: "conv-1", home: root.path, files: [])
            let sent = try #require(MigrationOffer(json: offer.json))
            let record = try #require(server.startCarried(sent, id: id, cwd: root.path, notice: "Moved here."))
            #expect(record.info.route == .ori)
            _ = server.startsNativeAgent(record)
        }
        #expect(hosting.starts.withLock { $0.count } == 1, "Ori Codex isn't installed")
        #expect(server.session("waits")?.notice?.contains("Ori Codex can't start") == true)
    }

    /// Neither a computer nor a client from before routes, which would lose
    /// it, takes one.
    @Test func aRouteIsNotLostToAnOlderVisor() async throws {
        let record = session(.claude, route: .ori)
        var ask = Envelope(type: "migration")
        ask.session = record.info.id
        #expect(await server.migrationOffer(ask).message?.contains("Update Visor on this device") == true)
        ask.route = .ori
        #expect(await server.migrationOffer(ask).message?.contains("Update Visor") != true)

        let folder = root.appendingPathComponent("work").path
        var info = record.info
        info.cwd = folder
        let resume = "abcdabcd-1111-2222-3333-444444444444"
        let conversation = MigrationFile(id: "conversation-0", place: "projects/{project}/\(resume).jsonl", size: 1, packed: false)
        var planning = Envelope(type: "migration")
        planning.offer = MigrationOffer(token: "t", from: "Other", session: info, resumeID: resume, home: root.path, files: [conversation])
        let answer = await server.migrationPlan(planning)
        let plan = try #require(answer.plan.flatMap { MigrationPlan(json: $0.json) }, Comment(rawValue: answer.message ?? "no plan"))
        #expect(plan.route == .ori && plan.refusal(of: info, to: "Studio") == nil)
        let older = MigrationPlan(id: "p", cwd: folder, agentInstalled: true)
        #expect(older.refusal(of: info, to: "Studio") == "Studio needs a newer Visor to take this session: the one there would start it as Claude Code, not Ori Claude.")
        info.route = nil
        #expect(older.refusal(of: info, to: "Studio") == nil)
    }

    /// What runs Claude Code itself, on the computer's own account, is
    /// refused for one that another account pays for.
    @Test func theAgentsOwnAccountIsNotUsedBesideARoute() throws {
        let record = session(.claude, route: .ori)
        server.deliver("/login", to: record)
        #expect(record.signIn == nil && record.notice?.contains("Ori Claude doesn't use Claude Code's sign-in") == true, "\(record.notice ?? "nothing said")")
        #expect(!server.commands(for: record).contains { $0.name == "login" })
        VisorServer.superCompactTool = "/bin/false"
        defer { VisorServer.superCompactTool = nil }
        let answer = server.startSuperCompact(record)
        #expect(answer.status == 400 && answer.body.contains("own Claude account") && server.superCompaction == nil)
    }

    @Test func aRoutesPlanIsNotTheAgentsAccount() {
        let record = session(.claude, route: .ori)
        server.handle(.plan("API key", subscription: false), from: record)
        #expect(server.account(for: .claude) == nil)
    }
}
}

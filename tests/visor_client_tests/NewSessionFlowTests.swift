// A server that sets its sessions up its own way: named choices in place
// of folders, sessions that start with their first message, and — where it
// keeps no titles, archive or ending of its own — renaming, archiving and
// removing kept on this device, by record.

import Foundation
@testable import VisorClient
import VisorProtocol
import VisorServices
import XCTest

@MainActor
final class NewSessionFlowTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        AgentServerConnection.cache = .inMemory()
        ScriptedProvider.server = ScriptedServer()
        ScriptedProvider.servers = [:]
        AgentServerProviders.register(ScriptedProvider())
        VisorHost.settings = MemorySettings()
    }

    private func settle() async {
        for _ in 0..<40 { await Task.yield() }
    }

    private let record = AgentServerRecord(name: "Hosted", address: "https://agents.example.com", secret: "", provider: "scripted")

    private func connected(_ server: ScriptedServer) async -> AgentServerConnection {
        ScriptedProvider.servers[record.id] = server
        let host = AgentServerConnection(record: record)
        host.connect()
        for _ in 0..<5 { await settle() }
        return host
    }

    private func session(_ id: String, title: String = "Run", archived: Bool = false) -> SessionInfo {
        SessionInfo(id: id, agent: .claude, cwd: "tmpl-web", title: title, archived: archived, created: 0)
    }

    /// A session started by a route isn't moved to a computer whose Visor
    /// doesn't say that route back: it would start the plain agent.
    func testARoutedSessionIsNotMovedToAnOlderVisor() async throws {
        let (here, there) = (ScriptedServer(), ScriptedServer())
        var routed = session("s")
        routed.route = .ori
        here.offer = MigrationOffer(token: "t", from: "Here", session: routed, resumeID: "c", home: "/h", files: [])
        there.plan = MigrationPlan(id: "p", cwd: "/w", agentInstalled: true)
        let from = await connected(here)
        ScriptedProvider.servers["there"] = there
        let to = AgentServerConnection(record: AgentServerRecord(id: "there", name: "Studio", address: "https://there.example.com", secret: "", provider: "scripted"))
        let move = SessionMigration(session: routed, from: from, to: to)
        await move.prepare()
        XCTAssertEqual(move.phase, .failed("Studio needs a newer Visor to take this session: the one there would start it as Claude Code, not Ori Claude."))
        there.plan?.route = .ori
        await move.prepare()
        XCTAssertEqual(move.phase, .ready)
    }

    /// The server's choices are asked for once it connects, and a session
    /// started from one is grouped under it, by its title.
    func testChoicesInPlaceOfFolders() async throws {
        let server = ScriptedServer()
        server.starting = SessionStarting(fromChoices: true)
        server.choices = [StartChoice(id: "tmpl-web", title: "Web app"), StartChoice(id: "tmpl-cli", title: "Command line")]
        let host = await connected(server)
        XCTAssertEqual(host.startChoices.map(\.id), ["tmpl-web", "tmpl-cli"])
        let id = try await host.start(agent: .claude, cwd: "tmpl-web", title: "", skipPermissions: true)
        XCTAssertEqual(server.started.map(\.cwd), ["tmpl-web"])
        XCTAssertEqual(host.projects.first { $0.cwd == "tmpl-web" }?.name, "Web app")
        XCTAssertTrue(host.sessions.contains { $0.id == id })
    }

    /// A session that starts with its first message: started, then sent it,
    /// by default.
    func testAFirstMessageStartsTheSession() async throws {
        let server = ScriptedServer()
        server.starting = SessionStarting(withFirstMessage: true)
        let host = await connected(server)
        let id = try await host.start(agent: .claude, cwd: "~", title: "", skipPermissions: true, firstMessage: "Fix the build")
        XCTAssertEqual(server.started.map(\.id), [id])
        XCTAssertEqual(server.sent.map(\.1), ["Fix the build"])
        XCTAssertEqual(server.subscribed, [id])
    }

    /// New Session in the computer's Sessions container: offered while it
    /// takes sessions; the session started there with its model, effort
    /// and first message, listed placed in it and subscribed; a refusal
    /// thrown in the server's words, nothing listed.
    func testASessionStartedInTheContainer() async throws {
        let server = ScriptedServer()
        server.containerStatus = ContainerStatus(state: .stopped, enabled: true, canRun: true)
        let host = await connected(server)
        XCTAssertTrue(host.takesContainerSessions)
        let id = try await host.startInContainer(title: "Born there", model: "sonnet", effort: "high", firstMessage: "Hello")
        XCTAssertEqual(server.startedInContainer.map(\.title), ["Born there"])
        XCTAssertEqual(server.startedInContainer.first?.model, "sonnet")
        XCTAssertEqual(server.startedInContainer.first?.effort, "high")
        XCTAssertEqual(server.startedInContainer.first?.text, "Hello")
        XCTAssertEqual(host.sessions.first { $0.id == id }?.placement, .container)
        XCTAssertEqual(server.subscribed, [id])

        server.containerRefusal = "The Sessions container is off: turn it on in Settings › Sessions Container."
        do {
            _ = try await host.startInContainer(title: "", model: nil, effort: nil)
            XCTFail("started, though refused")
        } catch {
            XCTAssertEqual(VisorAgentServer.problem(error), "The Sessions container is off: turn it on in Settings › Sessions Container.")
        }
        XCTAssertEqual(server.startedInContainer.count, 1, "nothing started")
    }

    /// Ori's agents, offered in the container where it says it can start
    /// them, whatever the computer itself has; the session started so takes
    /// the container's models.
    func testAnOriSessionStartedInTheContainer() async throws {
        let server = ScriptedServer()
        var status = ContainerStatus(state: .running, enabled: true, canRun: true)
        XCTAssertEqual(status.choices, [AgentChoice(.claude)], "a server from before says nothing of Ori")
        status.routes = ["claude": [AgentRouteCatalog(route: .ori, models: [AgentModel(id: "by-ori", title: "By Ori", efforts: [])])]]
        XCTAssertEqual(status.choices, [AgentChoice(.claude), AgentChoice(.claude, by: .ori)])
        XCTAssertTrue(status.canMove("claude", by: .ori))
        XCTAssertFalse(status.canMove("claude", by: AgentRoute(rawValue: "other")))
        server.containerStatus = status
        let host = await connected(server)
        let id = try await host.startInContainer(agent: .claude, by: .ori, title: "", model: nil, effort: nil)
        XCTAssertEqual(host.sessions.first { $0.id == id }?.route, .ori)
    }

    /// While New Session is open, what the container can start is taken as
    /// it is found out; no answer changes nothing.
    func testNewSessionHearsOfOriInTheContainer() async throws {
        let server = ScriptedServer()
        server.containerStatus = ContainerStatus(state: .running, enabled: true, canRun: true)
        let host = await connected(server)
        XCTAssertEqual(host.container?.choices, [AgentChoice(.claude)])
        let watching = Task { await host.watchContainer(every: .milliseconds(5)) }
        server.containerStatus?.routes = ["claude": [AgentRouteCatalog(route: .ori)]]
        for _ in 0..<400 where host.container?.choices.count == 1 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(host.container?.choices, [AgentChoice(.claude), AgentChoice(.claude, by: .ori)])
        server.containerStatus = nil
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(host.container?.choices.count, 2)
        watching.cancel()
        await watching.value
    }

    /// Not offered by a computer whose container is off, or that has none.
    func testNoContainerNoSessionsThere() async {
        let server = ScriptedServer()
        server.containerStatus = ContainerStatus(state: .off, enabled: false, canRun: true)
        let off = await connected(server)
        XCTAssertFalse(off.takesContainerSessions)
        let none = await connected(ScriptedServer())
        XCTAssertFalse(none.takesContainerSessions)
    }

    /// A list from a server of 0.49 or before that says containers are on
    /// offer is read as any other list: the flag is passed over.
    func testAnOldServersContainerFlagIsPassedOver() {
        let said = VisorAgentServer.translate(#"{"type":"sessions","sessions":[],"container":true}"#)
        guard case .sessions(let list)? = said else { return XCTFail("not a list: \(String(describing: said))") }
        XCTAssertEqual(list, [])
    }

    /// Renamed, archived and removed here, for a server that keeps none of
    /// it: nothing asked of the server, laid over every list it sends, and
    /// kept for the record.
    func testRenamingAndArchivingAreKeptHereForAServerWithout() async {
        let server = ScriptedServer()
        server.managesSessions = false
        let host = await connected(server)
        server.deliver(.sessions([session("a"), session("b"), session("c")]))
        host.rename("a", title: "Login page")
        host.archive("b")
        host.end("c")
        XCTAssertTrue(server.actions.isEmpty, "nothing asked of the server")
        XCTAssertEqual(host.sessions.map(\.id), ["a", "b"])
        XCTAssertEqual(host.sessions.first?.title, "Login page")
        XCTAssertEqual(host.archivedSessions.map(\.id), ["b"])

        // The server's next list says nothing of it; the edits stand.
        server.deliver(.sessions([session("a"), session("b"), session("c"), session("d")]))
        XCTAssertEqual(host.sessions.map(\.id), ["a", "b", "d"])
        XCTAssertEqual(host.sessions.first?.title, "Login page")
        host.unarchive("b")
        XCTAssertEqual(host.archivedSessions, [])

        // Kept for the record: a new connection to it has them.
        host.disconnect()
        let again = await connected(server)
        server.deliver(.sessions([session("a"), session("b"), session("c")]))
        XCTAssertEqual(again.sessions.map(\.title), ["Login page", "Run"])
    }

    /// A server that keeps them itself is asked, as before.
    func testAServerThatKeepsThemIsAsked() async {
        let server = ScriptedServer()
        let host = await connected(server)
        server.deliver(.sessions([session("a")]))
        host.rename("a", title: "New")
        host.archive("a")
        for _ in 0..<3 { await settle() }
        XCTAssertEqual(server.actions.map(\.0), [.rename(title: "New"), .archive])
    }
}

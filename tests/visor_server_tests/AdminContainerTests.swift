// The admin container beside the Sessions container (docs/containers.md,
// "The admin container"): its settings kept as `containers.admin`, the
// Sessions container's as `containers.default` (read from `container` in a
// file from before); its switch, CPUs, memory and idle minutes over `PUT
// /api/settings`, said in `GET /api/settings`; its status and Start, Stop
// and Restart at `/api/container/admin…`, answered by its own engine; and
// turning it on alone giving agent-proxy a relay port, as the Sessions
// container's does, each engine told of the settings.

import Foundation
import Synchronization
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

extension ServerTests {
@Suite @MainActor final class AdminContainerTests {
    /// An engine that keeps what it's asked and told, and says its name.
    final class NamedEngine: SessionsContainer {
        let name: String
        let calls = Mutex<[String]>([])
        let told = Mutex<[ServerSettings]>([])

        init(_ name: String) { self.name = name }

        func status() async -> ContainerStatus { said("status", .stopped) }
        func start() async -> ContainerStatus { said("start", .running) }
        func stop() async -> ContainerStatus { said("stop", .stopped) }
        func restart() async -> ContainerStatus { said("restart", .running) }

        private func said(_ call: String, _ state: ContainerState) -> ContainerStatus {
            calls.withLock { $0.append(call) }
            return ContainerStatus(state: state, enabled: true, canRun: true, errors: [name])
        }

        var sharedFolders: [String] { ["/Volumes/Sessions"] }
        func startAgent(_ agent: ContainerAgent) async throws -> any ContainerAgentRun { throw CancellationError() }
        func settingsChanged(_ settings: ServerSettings) { told.withLock { $0.append(settings) } }
        func loopbackPortIsFree(_ port: Int) -> Bool { true }
    }

    private var server: VisorServer!
    private var root: URL!

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-admin-container-tests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: ServerTestCase.freePort())
        server.password = "pw"
        server.hostResources = { (10, 32 << 30) }
    }

    isolated deinit {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func call(_ method: String, _ path: String, body: String = "") async -> HTTPResponse {
        let request = HTTPRequest(method: method, path: path, headers: ["authorization": "Bearer pw"], body: body, trusted: false)
        return await withCheckedContinuation { done in
            server.route(request) { done.resume(returning: $0) }
        }
    }

    private func status(_ response: HTTPResponse) -> ContainerStatus? {
        parseJSON(response.body).flatMap(ContainerStatus.init(json:))
    }

    private func decoded(_ json: String) throws -> ServerSettings {
        try JSONDecoder().decode(ServerSettings.self, from: Data(json.utf8))
    }

    @Test func anOldFilesContainerIsTheDefaultAndWrittenBothWays() throws {
        let old = try decoded(#"{"container":{"enabled":true,"cpus":6}}"#)
        #expect(old.container?.enabled == true && old.container?.cpus == 6)
        #expect(old.adminContainer == nil, "no admin container in a file from before it")
        let written = try #require(parseJSON(String(decoding: try JSONEncoder().encode(old), as: UTF8.self)))
        #expect(written["container"]["cpus"].int == 6 && written["container"]["enabled"].bool == true,
                "the old key written too, for a server rolled back")
        #expect(written["containers"]["default"]["cpus"].int == 6 && written["containers"]["default"]["enabled"].bool == true)
        #expect(written["containers"].object?["admin"] == nil)
        // Both, read back as written.
        var both = old
        var admin = ContainerSettings()
        admin.enabled = true
        admin.memoryGiB = 8
        both.adminContainer = admin
        let again = try JSONDecoder().decode(ServerSettings.self, from: JSONEncoder().encode(both))
        #expect(again.container == old.container && again.adminContainer == admin)
        // A server before 0.79 reads `container` alone: the default's, never the admin's.
        let both2 = try #require(parseJSON(String(decoding: try JSONEncoder().encode(both), as: UTF8.self)))
        #expect(both2["container"]["memoryGiB"].isNull && both2["container"]["cpus"].int == 6)
        // `containers` wins over a leftover `container`; one unreadable is none.
        let newer = try decoded(#"{"container":{"cpus":2},"containers":{"default":{"cpus":4},"admin":{"enabled":true}}}"#)
        #expect(newer.container?.cpus == 4 && newer.adminContainer?.enabled == true)
        let broken = try decoded(#"{"containers":{"default":{"cpus":4},"admin":7}}"#)
        #expect(broken.container?.cpus == 4 && broken.adminContainer == nil)
        // Neither: nothing written.
        let none = try #require(parseJSON(String(decoding: try JSONEncoder().encode(ServerSettings()), as: UTF8.self)))
        #expect(none.object?["containers"] == nil && none.object?["container"] == nil)
    }

    @Test func itsSwitchAndResourcesAreSetAndSaid() async throws {
        let changed = await call("PUT", "/api/settings",
                                 body: #"{"adminContainerEnabled":true,"adminContainerCPUs":4,"adminContainerMemoryGiB":12,"adminContainerIdleMinutes":20}"#)
        #expect(changed.status == 200, "\(changed.body)")
        let said = try #require(parseJSON(changed.body).flatMap(ServerControls.init(json:)))
        #expect(said.settings.adminContainerEnabled && said.settings.adminContainerCPUs == 4)
        #expect(said.settings.adminContainerMemoryGiB == 12 && said.settings.adminContainerIdleMinutes == 20)
        #expect(!said.settings.containerEnabled && said.settings.containerCPUs == nil, "the Sessions container's left as they were")
        let kept = ServerSettings.kept(at: VisorServer.settingsURL)
        #expect(kept.adminContainer?.enabled == true && kept.adminContainer?.cpus == 4 && kept.container == nil)
        // Back to the defaults; and refused, naming it, outside this computer's.
        #expect(await call("PUT", "/api/settings", body: #"{"adminContainerCPUs":null,"adminContainerMemoryGiB":"default"}"#).status == 200)
        #expect(ServerSettings.kept(at: VisorServer.settingsURL).adminContainer?.cpus == nil)
        let refused = await call("PUT", "/api/settings", body: #"{"adminContainerMemoryGiB":64}"#)
        #expect(refused.status == 400 && refused.body.contains("The admin container can have at most 28 GiB"), "\(refused.body)")
        let unreadable = await call("PUT", "/api/settings", body: #"{"adminContainerCPUs":"lots"}"#)
        #expect(unreadable.status == 400 && unreadable.body.contains("adminContainerCPUs"), "\(unreadable.body)")
    }

    /// An agent's reason, as its push shows it on a lock screen: one line,
    /// cut short.
    @Test func anAdminRequestsPushIsOneShortLine() {
        #expect(VisorServer.lockScreenText("merge #12\nthen\trelease") == "merge #12 then release")
        let long = VisorServer.lockScreenText(String(repeating: "a", count: 500))
        #expect(long.count == 120 && long.hasSuffix("…"))
        #expect(VisorServer.lockScreenText(String(repeating: "b", count: 120)).count == 120)
    }

    @Test func itsChangesRoundTripAsJSON() throws {
        let change = ServerControlsChange.adminContainer(enabled: true, cpus: .to(3), memoryGiB: .byDefault, idleMinutes: .to(15))
        #expect(ServerControlsChange(json: try #require(parseJSON(change.json.encoded()))) == change)
        var settings = ServerControls.Settings(containerEnabled: true)
        settings.adminContainerEnabled = true
        settings.adminContainerMemoryGiB = 8
        #expect(ServerControls.Settings(json: settings.json) == settings)
        let before = ServerControls.Settings(json: .object(["containerEnabled": .bool(true)]))
        #expect(!before.adminContainerEnabled && before.adminContainerIdleMinutes == 30, "from a server before it: off")
    }

    @Test func withoutItsEngineItsOffAndSaysWhy() async throws {
        server.sessionsContainer = NamedEngine("sessions")
        let read = try #require(status(await call("GET", "/api/container/admin")))
        #expect(read.state == .off && read.errors == [VisorServer.noAdminContainerEngine])
    }

    @Test func eachEngineAnswersItsOwnPaths() async throws {
        let sessions = NamedEngine("sessions")
        let admin = NamedEngine("admin")
        server.sessionsContainer = sessions
        server.adminContainer = admin
        #expect(status(await call("GET", "/api/container"))?.errors == ["sessions"])
        #expect(status(await call("GET", "/api/container/admin"))?.errors == ["admin"])
        #expect(status(await call("POST", "/api/container/admin/start"))?.state == .running)
        #expect(status(await call("POST", "/api/container/admin/stop"))?.state == .stopped)
        #expect(status(await call("POST", "/api/container/admin/restart"))?.state == .running)
        #expect(admin.calls.withLock { $0 } == ["status", "start", "stop", "restart"])
        #expect(sessions.calls.withLock { $0 } == ["status"], "the Sessions container left alone")
        #expect(await call("GET", "/api/container/admin/start").status == 404)
        #expect(await call("POST", "/api/container/admin/reboot").status == 404)
        #expect(await call("POST", "/api/container/admin/claude").status != 200, "Claude's accounts are at /api/container/claude")
    }

    @Test func turningItOnAloneGivesAgentProxyARelayPortAndBothAreTold() async throws {
        let sessions = NamedEngine("sessions")
        let admin = NamedEngine("admin")
        server.sessionsContainer = sessions
        server.adminContainer = admin
        #expect(server.apply(.adminContainer(enabled: true)) == nil)
        #expect(server.settings.container?.enabled != true, "the Sessions container still off")
        #expect(server.settings.agentProxy?.relayPort == RelayPortChoice.preferred)
        #expect(admin.told.withLock { $0.last?.adminContainer?.enabled } == true)
        #expect(admin.told.withLock { $0.last?.agentProxy?.relayPort } == RelayPortChoice.preferred)
        #expect(sessions.told.withLock { $0.last?.agentProxy?.relayPort } == RelayPortChoice.preferred, "one port for both")
    }
}
}

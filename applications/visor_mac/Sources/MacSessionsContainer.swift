// The Sessions container in the server (in Visor.app's own process from
// 0.72.1, the server agent's, `Visor --server`, before; docs/containers.md):
// VisorContainer's engine on Apple's Containerization, given to the server
// as its SessionsContainer. Its settings are the
// server's, resolved for this Mac (its cores, the memory free when it
// starts); its assets and root filesystem on the Visor volume (Containers/),
// Sessions and Sources shared at their paths as volumes.json has them; its
// relay's socket in the data folder's run/ (this user's alone), carried to
// agent-proxy's relay port in this same process with the relay's token from
// the server's secrets; and the driver link's socket beside it, carried to
// this server's driver (agent_protocol's AgentDriver, 127.0.0.1:7434); and
// agent-proxy's authorities' certificates (GitHub's, at agentProxy's
// `caCertificate` or the data folder's `agent-proxy/ca.pem`, Anthropic's
// and the https entries' beside it), which its guest trusts; and the servers of agent-proxy's MCP
// pass-through, for its Claude (the container's Claude folder on Sessions).
// The sessions placed in it (the server's
// container runner) have their agent-wrappers started in it, and keep it
// from its idle stop.
// The admin container is another of these (`admin`): its own name
// (`visor-admin`, the lease its relay's header names), its own folder
// (Containers/admin), relay and driver sockets and relay token
// (agent-proxy/relay-token/visor-admin), and its own settings
// (ServerSettings.adminContainer); the same relay port and driver.

import DiskVolumes
import Foundation
import Synchronization
import VisorAgentProxyHost
import VisorContainer
import VisorContainerCore
import VisorContainerRunner
import VisorLaunchAgent
import VisorProtocol
import VisorServer

final class MacSessionsContainer: SessionsContainer {
    let engine: ContainerEngine
    /// The admin container's, rather than the Sessions container's.
    let admin: Bool
    /// The server's settings as last told.
    private let settings: KeptSettings

    /// `placed`: how many sessions are placed in it now, whose agents
    /// should run (the server's). `tellOwner`: the server's push to its owner.
    @MainActor
    init(settings: ServerSettings, admin: Bool = false, tellOwner: @escaping @Sendable (String) -> Void,
         placed: @escaping @Sendable () async -> Int) {
        self.admin = admin
        let kept = KeptSettings(settings)
        self.settings = kept
        let data = MacPlaces.data
        let status = MacPlaces.folders.data
        let run = data.appendingPathComponent("run", isDirectory: true)
        // In the app group's container instead, when the sockets go there.
        let group = MacPlaces.groupPlaces
        let volumes = DiskVolumes.locate(dataDirectory: status)
        let layout = VisorLayout.locate(volumes)
        // The admin container's own folder in place of Sessions: it shares
        // nothing writable with the Sessions container. Each at its usual
        // guest path, from its own volume or the Visor volume's folder.
        let area: VisorArea = admin ? .admin : .sessions
        let sessionsFolder = SharedFolder(host: layout.host(area), guest: layout.guest(area))
        let images = ContainerizationBackend()
        let name = admin ? ContainerEngine.adminName : ContainerEngine.name
        let token = KeptSecret(AgentProxySettings.relayTokenName(lease: name), in: ServerPlatform.current.secrets)
        let resources = Bundle.main.resourceURL
        let linux = resources?.appendingPathComponent("Linux", isDirectory: true)
        let manifest = ContainerManifest.inResources(resources)
        let proxyPlaces = MacAgentProxy.places
        let folder = admin ? ContainerLayout.admin : ContainerLayout.sessions
        let relaySocket = admin ? group?.adminRelaySocket : group?.relaySocket
        let driverSocket = admin ? group?.adminDriverSocket : group?.driverSocket
        let relayName = admin ? VisorPlaces.adminRelaySocketName : VisorPlaces.relaySocketName
        let driverName = admin ? VisorPlaces.adminDriverSocketName : VisorPlaces.driverSocketName
        var context = ContainerEngine.Context(
            name: name,
            host: .current,
            locate: { try ContainerLayout.locate(DiskVolumes.locate(dataDirectory: status), container: folder) },
            linuxPrograms: linux.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil },
            version: VisorMacApp.bundleVersion,
            sessions: sessionsFolder.guest,
            sessionsOnHost: sessionsFolder.host,
            relaySocket: relaySocket.map { URL(fileURLWithPath: $0) } ?? run.appendingPathComponent(relayName),
            relayToken: { token.value },
            driverSocket: driverSocket.map { URL(fileURLWithPath: $0) } ?? run.appendingPathComponent(driverName),
            driverPort: MacServer.agentProtocolPort,
            authorities: {
                [kept.current.agentProxy?.caCertificate ?? proxyPlaces.caCertificate, proxyPlaces.anthropicCertificate,
                 proxyPlaces.entriesCertificate]
                    .map { URL(fileURLWithPath: $0) }
            },
            assets: images,
            backend: ContainerizationMachines(images: images),
            configuration: {
                let volumes = DiskVolumes.locate(dataDirectory: status)
                let layout = VisorLayout.locate(volumes)
                let sources = layout.readyHost(.sources, in: volumes).map { SharedFolder(host: $0, guest: layout.guest(.sources)) }
                return Self.configuration(kept.current, admin: admin, manifest: manifest, sources: sources, sessions: sessionsFolder)
            },
            placedSessions: placed,
            openFiles: { HostOpenFiles.current },
            log: { ServerPlatform.current.log($0) })
        context.rosetta = { .current }
        context.tellOwner = tellOwner
        // Asked as the TERM comes: a watch may be the one that sends it.
        let watchLock = RelaunchWatchLock.url.path
        context.termGrace = { RelaunchWatchHolder.termGrace(launchd: MacServer.termGrace.withLock { $0 }, watchLock: watchLock) }
        // The admin container keeps to its image's.
        if !admin { context.agentPackages = { AgentPackageStore(root: $0, source: AgentPackageDownloads()) } }
        context.imageAccess = {
            let settings = kept.current
            return try ContainerImageKeys.access(admin ? Self.adminSettings(settings).image : settings.container?.image)
        }
        engine = ContainerEngine(context: context)
    }

    /// The settings as the engine takes them, for this Mac: the checkouts'
    /// folder the setting's (shared at the same path), else the Sources
    /// folder when it's there (`sources`: the Sources volume, or the Visor
    /// volume's Sources/ at /Volumes/Sources); and agent-proxy's MCP
    /// pass-through's servers for the Claude folder in Sessions
    /// (`sessions`), and its CLAUDE.md, importing the checkouts' AGENTS.md.
    /// Files are written at the host's paths; what they say is the guest's.
    static func configuration(_ settings: ServerSettings, admin: Bool = false, manifest: ContainerManifest?, sources: SharedFolder?,
                              sessions: SharedFolder) -> ContainerEngineConfiguration {
        let container = admin ? Self.adminSettings(settings) : settings.container ?? ContainerSettings()
        let claudeFolder = VisorServer.containerClaudeFolder(sessions: sessions.host)
        let info = ProcessInfo.processInfo
        let address = container.image.flatMap { ContainerImageAddress($0.address) }
        if admin {
            // Its Admin volume alone (`sessions`): no checkouts' folder, no
            // Sources; its Claude steered by Visor alone, its MCP servers
            // Visor's alone.
            var configuration = ContainerEngineConfiguration(
                enabled: container.enabled,
                cpus: container.resolvedCPUs(cores: info.activeProcessorCount),
                memoryGiB: container.resolvedMemoryGiB(availableBytes: HostMemory.availableBytes, physicalBytes: HostMemory.physicalBytes),
                idleMinutes: container.idleMinutes,
                image: address.flatMap { ImageDigest($0.digest) } ?? ContainerAssets.image(manifest: manifest, override: container.imageDigest),
                relayPort: settings.agentProxy?.relayPort,
                checkouts: nil,
                claudeMCP: ContainerClaudeMCP(folder: claudeFolder, servers: VisorServer.containerMCPServers(settings.agentProxy),
                                              entries: VisorServer.containerMCPEntries(settings.agentProxy, lease: AgentProxySettings.adminLease), strict: true))
            configuration.managedClaude = ContainerManagedClaude(instructions: VisorServer.adminClaudeInstructions(admin: sessions.guest),
                                                                 userFolder: claudeFolder)
            configuration.bazelrc = container.bazelrc
            configuration.diskGiB = container.resolvedDiskGiB
            configuration.rosetta = container.rosetta
            if let address { configuration.imageRepository = address.repository }
            configuration.imageChosen = address != nil || container.imageDigest != nil
            return configuration
        }
        let checkouts = container.checkouts.map { SharedFolder($0) } ?? sources
        var configuration = ContainerEngineConfiguration(
            enabled: container.enabled,
            cpus: container.resolvedCPUs(cores: info.activeProcessorCount),
            memoryGiB: container.resolvedMemoryGiB(availableBytes: HostMemory.availableBytes, physicalBytes: HostMemory.physicalBytes),
            idleMinutes: container.idleMinutes,
            image: address.flatMap { ImageDigest($0.digest) } ?? ContainerAssets.image(manifest: manifest, override: container.imageDigest),
            relayPort: settings.agentProxy?.relayPort,
            checkouts: checkouts?.guest,
            claudeMCP: ContainerClaudeMCP(folder: claudeFolder, servers: VisorServer.containerMCPServers(settings.agentProxy),
                                          entries: VisorServer.containerMCPEntries(settings.agentProxy, lease: AgentProxySettings.sessionsLease)),
            claudeInstructions: ContainerClaudeInstructions(folder: claudeFolder, checkouts: checkouts?.guest, sessions: sessions.guest))
        configuration.checkoutsOnHost = checkouts?.host
        if let address { configuration.imageRepository = address.repository }
        configuration.imageChosen = address != nil || container.imageDigest != nil
        configuration.diskGiB = container.resolvedDiskGiB
        configuration.rosetta = container.rosetta
        configuration.boxes = container.boxes
        configuration.bazelrc = container.bazelrc
        configuration.readOnlyDisks = container.disks
        for package in AgentPackage.allCases { configuration.agentPrograms[package] = container.agentPrograms[package.rawValue] }
        return configuration
    }

    /// The admin container's settings: its own, the Sessions container's
    /// image never among them (never a checkouts' folder either: it shares
    /// only the Admin volume).
    static func adminSettings(_ settings: ServerSettings) -> ContainerSettings {
        var admin = settings.adminContainer ?? ContainerSettings()
        admin.checkouts = nil
        return admin
    }

    func status() async -> ContainerStatus { await engine.status() }

    func start() async -> ContainerStatus { await engine.start() }

    func stop() async -> ContainerStatus { await engine.stop() }

    func leave(soon: Bool) async { await engine.leave(soon: soon) }

    func restart() async -> ContainerStatus { await engine.restart() }

    func newDisk(wanted: Bool) async -> ContainerStatus { await engine.newDisk(wanted: wanted) }

    var sharedFolders: [String] { engine.sharedFolders(engine.context.configuration()) }

    var shares: [SharedFolder] { engine.sharedFolderPairs(engine.context.configuration()) }

    /// Visor's containers folder, where it keeps and rewrites the root disks
    /// and templates: a read-only disk's file may not be in it.
    var reservedDiskFolders: [String] { ((try? engine.context.locate())?.root.path).map { [$0] } ?? [] }

    func startAgent(_ agent: ContainerAgent) async throws -> any ContainerAgentRun { try await engine.startAgent(agent) }

    /// The Sessions container's alone; one the keychain doesn't tell of now
    /// counts, and its request says why it can't go on.
    func hasOpenRouterKey() async -> Bool { !admin && OwnerOpenRouter.store.kept() != .none }

    func makeBox(_ name: String, session: String) async throws -> (folder: String, process: Int) { try await engine.makeBox(name, session: session) }

    func boxes(measured: Bool) async -> [ContainerBox]? { await engine.boxes(measured: measured) }

    func endBoxes(of session: String) async {
        do { try await engine.endBoxes(of: session) } catch { ServerPlatform.current.log("container: session \(session)'s boxes weren't ended: \(error)") }
    }

    func deleteBoxes(of session: String) async {
        do { try await engine.deleteBoxes(of: session) } catch { ServerPlatform.current.log("container: session \(session)'s boxes weren't deleted: \(error)") }
    }

    func programs() async -> [String: AgentPrograms] {
        Dictionary(uniqueKeysWithValues: await engine.programs().map { ($0.key.rawValue, $0.value) })
    }

    func newestProgram(_ program: String) async throws -> String { try await engine.newestVersion(of: Self.package(program)) }

    func fetchProgram(_ program: String, _ version: String) async throws { try await engine.fetchProgram(Self.package(program), version) }

    private static func package(_ program: String) throws -> AgentPackage {
        guard let package = AgentPackage(rawValue: program) else { throw AgentPackageError.notHere }
        return package
    }

    func run(_ command: ContainerCommand) async throws -> ContainerCommandOutput { try await engine.run(command) }

    @MainActor
    func settingsChanged(_ settings: ServerSettings) {
        let before = self.settings.replace(with: settings)
        // A relay port given (the container turned on): agent-proxy, in
        // this process, listens on it. The Sessions container's tells it,
        // for both.
        if !admin, before.agentProxy != settings.agentProxy { MacAgentProxy.refold(settings.agentProxy) }
        let engine = engine
        Task { await engine.configurationChanged() }
    }

    func loopbackPortIsFree(_ port: Int) -> Bool { LoopbackPort.isFree(port) }
}

/// The server's settings, as the engine reads them from any thread.
private final class KeptSettings: Sendable {
    private let value: Mutex<ServerSettings>

    init(_ settings: ServerSettings) { value = Mutex(settings) }

    var current: ServerSettings { value.withLock { $0 } }

    /// `settings` kept; what was kept before.
    func replace(with settings: ServerSettings) -> ServerSettings {
        value.withLock { held in
            defer { held = settings }
            return held
        }
    }
}

// Stands up what a throwaway container needs — agent-proxy's relay listener in
// this process on a free loopback port, its token in memory — and boots real
// containers on the real engine and the Containerization backend, sharing the
// fetched assets in --work between them. Mirrors //tools/e2e/container's boot.
//
// VERIFY ON THE LEASE: the relay lease/token names (AgentProxySettings) and
// that two engines can run at once through one process are the two spots most
// likely to need a touch when this first compiles and runs; check 5 uses two
// rigs (two relays) so each container keeps its own sessions-lease token.

import Foundation
import VisorAgentProxy
import VisorAgentProxyHost
import VisorContainer
import VisorContainerCore
import VisorProtocol
import VisorServer

final class TrialRig {
    let options: Options
    /// The Containers layout root (the shared assets live here).
    let containersRoot: URL
    /// Short folder for the unix sockets and agent-proxy's data.
    let run: URL
    let sessions: String
    let images = ContainerizationBackend()

    private let secrets = MemorySecrets()
    private var proxy: AgentProxyHost.Running?
    private var relayPort = 0
    private var token: String?

    init(options: Options, work: URL, run: URL, sessions: String) {
        self.options = options
        containersRoot = work.appendingPathComponent("Visor/Containers", isDirectory: true)
        self.run = run
        self.sessions = sessions
    }

    func startProxy() throws {
        guard let port = RelayPortChoice.choose(isFree: { LoopbackPort.isFree($0) }) else {
            throw TrialError("no loopback port is free for the relay")
        }
        try FileManager.default.createDirectory(at: run.appendingPathComponent("data"), withIntermediateDirectories: true)
        let places = AgentProxyHost.Places(dataDirectory: run.appendingPathComponent("data"))
        guard let running = AgentProxyHost.start(AgentProxySettings(relayPort: port), places: places, secrets: secrets,
                                                 version: "disk-trial", log: { DiskTrial.say("agent-proxy: \($0)") }),
              running.relay != nil else {
            throw TrialError("agent-proxy's relay listener didn't start on port \(port)")
        }
        proxy = running
        relayPort = port
        token = secrets.get(AgentProxySettings.secretKey(AgentProxySettings.relayTokenName(lease: AgentProxySettings.sessionsLease)))
    }

    func stopProxy() { proxy?.stop() }

    /// Boots a container (the sessions relay lease) whose layout folder is
    /// `layoutName`, with `disks` attached, runs `body` while it's up, and
    /// stops it. `layoutName` differs per concurrent container so their
    /// root-filesystem clones don't clash; the relay lease stays the sessions
    /// one, so the same disk file can be shared by two rigs.
    func withContainer(name layoutName: String, disks: [ContainerReadOnlyDisk],
                       body: (ContainerEngine) async throws -> Void) async throws {
        let layout = ContainerLayout(root: containersRoot, container: layoutName)
        let relaySocket = run.appendingPathComponent("\(layoutName).sock")
        guard let driverPort = (47_500..<47_900).first(where: { LoopbackPort.isFree($0) }) else {
            throw TrialError("no loopback port is free for the driver link")
        }
        let token = self.token
        var configuration = ContainerEngineConfiguration(enabled: true, cpus: options.cpus, memoryGiB: options.memoryGiB,
                                                         idleMinutes: 30, image: options.image, relayPort: relayPort)
        configuration.readOnlyDisks = disks
        let engine = ContainerEngine(context: ContainerEngine.Context(
            host: .current, locate: { layout }, linuxPrograms: options.linux, version: "disk-trial-\(layoutName)",
            sessions: options.sessions, relaySocket: relaySocket, relayToken: { token }, driverPort: driverPort,
            assets: images, backend: ContainerizationMachines(images: images),
            configuration: { configuration }, log: { DiskTrial.say($0) }))

        let status = await engine.start()
        guard status.state == .running else {
            DiskTrial.say("boot log: \(Self.tail(layout.bootLog))")
            DiskTrial.say("relay-client: \(Self.tail(layout.log(process: "relay-client")))")
            _ = await engine.stop()
            throw TrialError("the container didn't start: \(status.state.rawValue); \(status.errors.joined(separator: "; "))")
        }
        do {
            try await body(engine)
        } catch {
            _ = await engine.stop()
            throw error
        }
        _ = await engine.stop()
    }

    static func tail(_ url: URL) -> String {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? "(none)"
        return text.split(separator: "\n").suffix(20).joined(separator: "\n")
    }
}

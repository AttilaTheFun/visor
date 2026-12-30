// Stands up what a throwaway container needs — agent-proxy's relay listener in
// this process on a free loopback port, its token in memory — and boots real
// containers on the real engine and the Containerization backend, sharing the
// fetched assets in --work between them. Mirrors //tools/e2e/container's boot.
//
// Nothing the real Sessions or Sources volumes is shared or written: the only
// read-write share is <work>/sessions, and the only read-only share is the
// --linux programs folder. describeShares() lists them so it can be seen.

import Foundation
import Synchronization
import VisorAgentProxy
import VisorAgentProxyHost
import VisorContainer
import VisorContainerCore
import VisorProtocol
import VisorServer

final class TrialRig {
    let options: Options
    /// The Containers layout root (the shared assets live here), in --work.
    let containersRoot: URL
    /// The one read-write share, in --work (never the real Sessions volume).
    let sessionsHost: URL
    /// Short folder for the unix sockets and agent-proxy's data.
    let run: URL
    let images = ContainerizationBackend()

    /// Where <work>/sessions is mounted in the guest.
    static let sessionsInGuest = "/Volumes/Sessions"

    private let secrets = MemorySecrets()
    private let book = Logbook()
    private var proxy: AgentProxyHost.Running?
    private var relayPort = 0
    /// The boxes in the settings, which the engine reads at each of its
    /// steps, as Visor's are read: nil, off.
    private let boxesSet = BoxesSetting()
    var boxes: ContainerBoxes? {
        get { boxesSet.value.withLock { $0 } }
        set { boxesSet.value.withLock { $0 = newValue } }
    }
    private var token: String?

    init(options: Options, work: URL, run: URL) {
        self.options = options
        containersRoot = work.appendingPathComponent("Visor/Containers", isDirectory: true)
        sessionsHost = work.appendingPathComponent("sessions", isDirectory: true)
        self.run = run
    }

    /// The folders shared into every container of this rig, for printing
    /// before the first boot: nothing writable outside --work.
    func describeShares() -> [String] {
        ["sessions (read-write) = \(sessionsHost.path)",
         "tools (read-only) = \(options.linux.path)",
         "checkouts = none (not configured)",
         "trust/authorities = none"]
    }

    func startProxy() throws {
        try FileManager.default.createDirectory(at: sessionsHost, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: run.appendingPathComponent("data"), withIntermediateDirectories: true)
        guard let port = RelayPortChoice.choose(isFree: { LoopbackPort.isFree($0) }) else {
            throw TrialError("no loopback port is free for the relay")
        }
        let places = AgentProxyHost.Places(dataDirectory: run.appendingPathComponent("data"))
        guard let running = AgentProxyHost.start(AgentProxySettings(relayPort: port), places: places, secrets: secrets,
                                                 version: "read-only-disk-trial", log: { DiskTrial.say("agent-proxy: \($0)") }),
              running.relay != nil else {
            throw TrialError("agent-proxy's relay listener didn't start on port \(port)")
        }
        proxy = running
        relayPort = port
        token = secrets.get(AgentProxySettings.secretKey(AgentProxySettings.relayTokenName(lease: AgentProxySettings.sessionsLease)))
    }

    func stopProxy() { proxy?.stop() }

    /// The log lines of the last boot (reset at each start), in order — so a
    /// check can see the engine's own sequence (the failed boot and the
    /// starting-again-without-the-disks line).
    func logLines() -> [String] { book.all() }

    private func makeEngine(name layoutName: String, disks: [ContainerReadOnlyDisk], linux: URL? = nil) throws -> ContainerEngine {
        let layout = ContainerLayout(root: containersRoot, container: layoutName)
        let relaySocket = run.appendingPathComponent("\(layoutName).sock")
        guard let driverPort = (47_500..<47_900).first(where: { LoopbackPort.isFree($0) }) else {
            throw TrialError("no loopback port is free for the driver link")
        }
        let token = self.token
        var configuration = ContainerEngineConfiguration(enabled: true, cpus: options.cpus, memoryGiB: options.memoryGiB,
                                                         idleMinutes: 30, image: options.image, relayPort: relayPort)
        configuration.readOnlyDisks = disks
        let config = configuration   // a let, so the Sendable config closure doesn't capture a var
        let boxesSet = self.boxesSet
        book.reset()
        let book = self.book   // a reference (Sendable); captured by the log closure
        return ContainerEngine(context: ContainerEngine.Context(
            host: .current, locate: { layout }, linuxPrograms: linux ?? options.linux, version: "read-only-disk-trial-\(layoutName)",
            sessions: Self.sessionsInGuest, sessionsOnHost: sessionsHost.path, relaySocket: relaySocket,
            relayToken: { token }, driverPort: driverPort, assets: images, backend: ContainerizationMachines(images: images),
            configuration: {
                var now = config
                now.boxes = boxesSet.value.withLock { $0 }
                return now
            }, log: { line in book.append(line); DiskTrial.say(line) }))
    }

    /// A container booted and running, which the caller stops.
    func startEngine(name layoutName: String, disks: [ContainerReadOnlyDisk] = [], linux: URL? = nil) async throws -> ContainerEngine {
        let engine = try makeEngine(name: layoutName, disks: disks, linux: linux)
        let status = await engine.start()
        guard status.state == .running else {
            if let layout = try? engine.context.locate() { DiskTrial.say("boot log: \(Self.tail(layout.bootLog))") }
            _ = await engine.stop()
            throw TrialError("the container didn't start: \(status.state.rawValue); \(status.errors.joined(separator: "; "))")
        }
        return engine
    }

    /// Boots a container (the sessions relay lease) whose layout folder is
    /// `layoutName`, with `disks` attached, runs `body` while it's up, and
    /// stops it.
    func withContainer(name layoutName: String, disks: [ContainerReadOnlyDisk],
                       body: (ContainerEngine) async throws -> Void) async throws {
        let engine = try await startEngine(name: layoutName, disks: disks)
        do {
            try await body(engine)
        } catch {
            _ = await engine.stop()
            throw error
        }
        _ = await engine.stop()
    }

    /// Times engine.start() alone (not the stop), then stops. For the cost
    /// check: a warm-up start first, then alternate with and without.
    func timedStart(name layoutName: String, disks: [ContainerReadOnlyDisk]) async throws -> Double {
        let engine = try makeEngine(name: layoutName, disks: disks)
        let began = Date()
        let status = await engine.start()
        let seconds = Date().timeIntervalSince(began)
        _ = await engine.stop()
        guard status.state == .running else { throw TrialError("a timed start didn't reach running: \(status.state.rawValue)") }
        return seconds
    }

    static func tail(_ url: URL) -> String {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? "(none)"
        return text.split(separator: "\n").suffix(20).joined(separator: "\n")
    }
}

/// A thread-safe line buffer the engine's log closure appends to. A reference
/// type so the closure captures the one buffer (a `Mutex` is non-copyable and
/// can't be captured by value).
private final class Logbook: Sendable {
    private let lines = Mutex<[String]>([])
    func reset() { lines.withLock { $0 = [] } }
    func append(_ line: String) { lines.withLock { $0.append(line) } }
    func all() -> [String] { lines.withLock { $0 } }
}

/// The setting, in a reference for the same reason.
private final class BoxesSetting: Sendable {
    let value = Mutex<ContainerBoxes?>(nil)
}

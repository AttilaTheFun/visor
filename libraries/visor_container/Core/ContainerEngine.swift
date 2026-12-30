// The Sessions container's engine (docs/containers.md), in Visor's
// background server: one long-lived container per Mac, booted from the
// assets in the Visor volume's Containers/ (Kata's kernel, vminit, a clone of the
// agent image's template), with no network interface, Sessions shared at
// the same path, Visor's Linux programs read-only at /opt/visor/bin, and
// agent-proxy's relay carried in as its only way out (HostRelay).
//
// - Started on first use (an exec, or Start), stopped once nothing has run
//   in it and no session has been placed in it for the idle minutes, and
//   started again at a server's start when a session is placed in it.
// - Visor's driver (agent_protocol's AgentDriver, 127.0.0.1:7434 on the Mac)
//   carried in too, on a socket of its own (the driver link, a UnixBridge
//   with no header: the agents' JWTs authenticate them) at
//   /run/visor/driver.sock, which relay-client forwards from the guest's
//   loopback (`--forward 7434=…`): the agents' wrappers dial
//   AGENT_DRIVER_URL=http://127.0.0.1:7434, as on the Mac, whether or not
//   agent-proxy's relay is up (startWrapper, for step 4's sessions).
// - Before it boots, the relay-client link check (ToolsFolder's rule on the
//   programs' copy); once booted, `relay-client check` run in it, asking
//   agent-proxy's health through the relay. If either fails it shows "no
//   egress", and processes (sessions) are refused.
// - An update restarts the server, and the container with it: the sessions
//   resume from Sessions (step 4's), a turn in progress interrupted.
//
// The VM itself is the backend's (ContainerBackend: Apple's Containerization
// on a Mac, a fake in the tests), so all of this is tested without
// virtualization.

import Foundation
import VisorProtocol

public actor ContainerEngine {
    public nonisolated let context: Context

    /// The Sessions container's name in the guest (the hostname), to
    /// Containerization and in its relay's header; the admin container's
    /// is `adminName`. An engine's own is its context's.
    public static let name = "visor-sessions"
    public static let adminName = "visor-admin"
    /// Where Visor's Linux programs are in the guest.
    public static let toolsInGuest = "/opt/visor/bin"
    /// relay-client in the guest.
    public static let relayClient = toolsInGuest + "/relay-client"
    /// agent_protocol's agent-wrapper in the guest: each session's agent.
    public static let agentWrapper = toolsInGuest + "/agent-wrapper"
    /// The driver link's socket in the guest.
    public static let driverInGuest = "/run/visor/driver.sock"
    /// agent-proxy's authorities' certificates in the guest (read-only), one
    /// file of them all (ContainerEngine+Trust), as Node's
    /// NODE_EXTRA_CA_CERTS takes them (VisorServer's
    /// containerAuthoritiesInGuest names it).
    public static let trustInGuest = "/opt/visor/trust"
    public static let authoritiesInGuest = trustInGuest + "/agent-proxy-ca.pem"
    /// The guest's loopback port relay-client forwards to it: the driver's
    /// port on the Mac, so the URL is the same in and out.
    public static let driverPortInGuest: UInt16 = 7434
    /// What the agents in it dial (AGENT_DRIVER_URL).
    public static let driverURL = "http://127.0.0.1:\(driverPortInGuest)"
    /// What the main process runs under relay-client: a process that waits,
    /// so everything else is exec'd.
    public static let waits = ["/bin/sh", "-c", "trap 'exit 0' TERM INT; while :; do sleep 86400 & wait $!; done"]
    /// Why it's held while its last VM hasn't ended.
    static let stuckHeld = "its last VM hasn't let go of its disk"
    /// How a refused restart's error begins.
    static let notRestarted = "not restarted, and still running as it was: "
    /// The room asked for a second disk to be worked on, and for an image
    /// to be fetched and unpacked.
    static let workingRoomGiB = 10, imageRoomGiB = 20
    /// The most errors kept for the status.
    static let errorsKept = 5

    var state: ContainerState = .stopped
    var since: Date
    var machine: (any ContainerMachine)?
    var relay: HostRelay?
    /// The driver link: the guest's /run/visor/driver.sock to Visor's driver.
    var driverLink: UnixBridge?
    var layout: ContainerLayout?
    /// What the running container was started with.
    var booted: (cpus: Int, memoryGiB: Int, diskGiB: Int, rosetta: Bool, image: ImageDigest)?
    /// The agents' programs fetched for it, and whether the running
    /// container was started with their folder.
    var packages: AgentPackageStore?
    var sharesAgents = false
    /// The one being fetched, and the last fetched of each: chosen next.
    var fetching: AgentPackage?
    var fetched: [AgentPackage: String] = [:]
    /// The fetched versions each process was started with.
    var programsRun: [String: [AgentPackage: String]] = [:]
    /// The image's own versions, as one start of it was asked.
    var imageSaid: (generation: Int, versions: Task<[AgentPackage: String], Never>)?
    /// Each boot's number: what a late word from an earlier one is told apart by.
    var generation = 0
    var starting: Task<Void, any Error>?
    var executions: [String: ContainerExecution] = [:]
    /// Since when nothing has run in it (nil while something does).
    var idleSince: Date?
    /// The last drop of the guest's cached files, and whether one is under
    /// way, and one that freed little was said.
    var lastDrop: LastDrop?
    var dropping = false
    var saidDropFreedLittle = false
    var egress: String?
    /// One look at the boxes, or one made, at a time.
    var boxing: Task<Void, Never>?
    var boxesMade = 0
    var errors: [String] = []
    var idleLoop: Task<Void, Never>?
    var openFilesLoop: Task<Void, Never>?
    var diskLoops: [Task<Void, Never>] = []
    /// Its disk, as its header had it last.
    var disk: ContainerDisk?
    /// The read-only disks a person added, as the last start had them (where
    /// each is mounted, and whether it's there). Empty before the first start.
    var readOnlyDiskStatus: [ContainerReadOnlyDiskStatus] = []
    /// When it last couldn't be written out while it ran; nil once it could.
    var writeOutFailed: Date?
    /// What was last said to the owner of its disk, where the disk's record
    /// can't keep it, and that disk's id (ContainerEngine+DiskNotice).
    var troubleSaid: (disk: String?, words: String)?
    /// Why it's held stopped (Stop, or turned off): its sessions' agents
    /// wait for Start Agent then. Nil once it starts again.
    var held: String?
    /// What its start waits for, while its image is fetched or unpacked.
    var preparing: String?
    /// Visor's process is about to end (leave): not started again.
    var leaving = false
    /// A stop under way: its VM still has the disk mounted, so nothing
    /// starts until it's done.
    var stopping: Task<Void, Never>?
    /// Its times, for an end of Visor's that waits for it.
    var stoppingLimits: EndLimits?
    /// The wait for its processes to end, which Visor's end shortens, and to
    /// how long (ContainerEngine+Leaving).
    var endingProcesses: Task<Void, Never>?
    var hurriedProcesses: Duration?
    /// The last VM, when it didn't end: it may still have the disk.
    var stuck: (any ContainerMachine)?

    public init(context: Context) {
        self.context = context
        since = context.now()
    }

    /// How it stands now.
    public func status() -> ContainerStatus {
        let configuration = context.configuration()
        let canRun = context.host.canRunContainer
        let shown: ContainerState = machine == nil && starting == nil && (!configuration.enabled || !canRun) ? .off : state
        var status = ContainerStatus(state: shown, enabled: configuration.enabled, canRun: canRun,
                               cpus: booted?.cpus ?? configuration.cpus, memoryGiB: booted?.memoryGiB ?? configuration.memoryGiB,
                               idleMinutes: configuration.idleMinutes, image: (booted?.image ?? configuration.image)?.value,
                               since: since.timeIntervalSince1970, processes: executions.count, relayPort: configuration.relayPort,
                               egress: egress, errors: errors,
                               held: machine == nil && starting == nil ? stuck.map { _ in Self.stuckHeld } ?? held : nil)
        status.rosetta = booted?.rosetta
        status.preparing = preparing
        status.disk = disk
        status.diskGiB = booted?.diskGiB ?? configuration.diskGiB
        status.newDiskWanted = (try? context.locate()).map { FileManager.default.fileExists(atPath: $0.newDiskMarker.path) } ?? false
        status.readOnlyDisks = readOnlyDiskStatus
        return status
    }

    /// A New Disk wanted (`true`) or called off (`false`): asking twice over,
    /// or calling off what was never asked, changes nothing. When wanted, at
    /// its next start the container gets a fresh, empty disk and the one
    /// there is set aside to recover from (never brought back by itself). A
    /// person's, in Settings. How it stands after.
    public func newDisk(wanted: Bool) async -> ContainerStatus {
        let files = FileManager.default
        do {
            let layout = try context.locate()
            if wanted {
                try files.createDirectory(at: layout.ownFolder, withIntermediateDirectories: true)
                // Tie the marker to the disk there now, so it can't replace a
                // later one; give that disk an id first if it has none.
                var id = RootfsRecord.read(layout.rootfsRecord)?.id
                if id == nil, var record = RootfsRecord.read(layout.rootfsRecord) {
                    record.id = UUID().uuidString
                    // Not try?: a failure here (a full volume) would leave the
                    // marker naming an id the record hasn't got, so the next
                    // start would quietly drop the ask. Fail loudly instead.
                    try record.write(layout.rootfsRecord)
                    id = record.id
                }
                try Data((id ?? "").utf8).write(to: layout.newDiskMarker, options: .atomic)
                context.log("container: a New Disk is wanted at its next start; the disk there is set aside to recover from")
            } else if files.fileExists(atPath: layout.newDiskMarker.path) {
                try files.removeItem(at: layout.newDiskMarker)
                context.log("container: a New Disk is called off")
            }
        } catch {
            note(error)
        }
        return status()
    }

    /// Started if it isn't running (Settings' Start, `POST /api/container/start`);
    /// with no egress, its check run again. How it stands after.
    public func start() async -> ContainerStatus {
        do {
            if state == .noEgress, machine != nil {
                try await checkEgressAgain()
            } else {
                try await ensureStarted()
            }
        } catch {
            note(error)
        }
        return status()
    }

    /// Stopped (Settings' Stop, `POST /api/container/stop`): what runs in it
    /// ends, and it's held stopped (its sessions' agents wait for Start
    /// Agent rather than starting it again). How it stands after.
    public func stop() async -> ContainerStatus {
        // Held first: what ends with it asks why as it ends.
        held = "it was stopped by hand"
        await stop(reason: "stopped by hand")
        return status()
    }

    /// Stopped and started again (Settings' Restart, `POST
    /// /api/container/restart`): a new image pinned meanwhile is taken
    /// now, and its sessions' agents are started again in it (the
    /// container runner's). Another image than the one it runs is fetched
    /// and checked first: where that fails, the one that runs is left as it was, and the
    /// error says so. How it stands after.
    public func restart() async -> ContainerStatus {
        let next = context.configuration()
        if machine != nil, next.enabled, next.image != booted?.image {
            do {
                try await prepareNextStart()
            } catch {
                note(Self.notRestarted + Self.describe(error))
                return status()
            }
            // What stopped an earlier try doesn't any more.
            errors.removeAll { $0.hasPrefix(Self.notRestarted) }
        }
        held = nil
        await stop(reason: "restarted")
        return await start()
    }

    /// The server has started: the container started again if a session is
    /// placed in it, and the idle stop, the Mac's open files and its disk watched.
    public func serverStarted(idleCheckEvery interval: Duration = .seconds(30), openFilesEvery look: Duration = .seconds(5),
                              writeOutEvery: Duration = .seconds(30), diskLookEvery: Duration = .seconds(300)) async {
        if idleLoop == nil {
            idleLoop = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    await self?.tick()
                }
            }
        }
        if openFilesLoop == nil {
            openFilesLoop = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: look)
                    await self?.giveBackOpenFiles()
                }
            }
        }
        if diskLoops.isEmpty {
            diskLoops = [Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: writeOutEvery)
                    await self?.writeOutDisk()
                }
            }, Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: diskLookEvery)
                    await self?.lookAtDisk()
                }
            }]
        }
        let configuration = context.configuration()
        guard configuration.enabled, context.host.canRunContainer else { return }
        let placed = await context.placedSessions()
        guard placed > 0 else { return }
        context.log("container: \(placed) session(s) placed in it: started with the server")
        do { try await ensureStarted() } catch { note(error) }
    }

    /// The settings changed: turned off, it's stopped; anything else takes
    /// effect at its next start.
    public func configurationChanged() async {
        let configuration = context.configuration()
        // Its Claude's MCP servers written again where they changed (an
        // entry of agent-proxy's edited): read by each agent at its start.
        if machine != nil { configuration.claudeMCP?.write(log: context.log) }
        if let packages, starting == nil { await tidyAgentPackages(packages, configuration) }
        if (!configuration.enabled || !context.host.canRunContainer), machine != nil || starting != nil {
            held = "it was turned off in Settings"
            await stop(reason: "turned off in Settings")
        } else if machine == nil, starting == nil {
            set(configuration.enabled && context.host.canRunContainer ? (state == .noEgress ? .noEgress : .stopped) : .off)
        }
    }

    /// Stopped, whatever it was doing; a start under way finished first.
    func stop(reason: String, limits: EndLimits = .stopping) async {
        if let starting { _ = try? await starting.value }
        // One stop at a time, a second caller waiting for the first's.
        if let stopping { return await stopping.value }
        guard let machine else {
            stopLinks()
            if state != .starting { set(context.configuration().enabled && context.host.canRunContainer ? .stopped : .off) }
            return
        }
        context.log("container: stopping (\(reason))")
        self.machine = nil
        generation += 1
        let task = Task { await self.finishStopping(machine, reason: reason, limits: limits) }
        stopping = task
        stoppingLimits = limits
        await task.value
    }

    private func finishStopping(_ machine: any ContainerMachine, reason: String, limits: EndLimits) async {
        await end(machine, limits)
        stopLinks()
        booted = nil
        sharesAgents = false
        executions.removeAll()
        programsRun.removeAll()
        idleSince = nil
        let configuration = context.configuration()
        set(configuration.enabled && context.host.canRunContainer ? .stopped : .off)
        context.log("container: stopped (\(reason))")
        stopping = nil
        stoppingLimits = nil
    }

    /// The relay and the driver link stopped, their sockets gone.
    func stopLinks() {
        relay?.stop()
        relay = nil
        driverLink?.stop()
        driverLink = nil
    }

    func set(_ next: ContainerState) {
        guard next != state else { return }
        state = next
        since = context.now()
    }

    /// An error kept for the status, and logged.
    func note(_ error: any Error) {
        note((error as? LocalizedError)?.errorDescription ?? "\(error)")
    }

    func note(_ text: String) {
        context.log("container: \(text)")
        errors.append(text)
        if errors.count > Self.errorsKept { errors.removeFirst(errors.count - Self.errorsKept) }
    }
}

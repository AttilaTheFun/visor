// The container engine against a fake backend (no VM, no virtualization):
// what it boots (no network, Sessions and the programs shared, the relay
// carried in, relay-client as the main process), the relay-client link check
// before the boot and `relay-client check` after it ("no egress" refusing
// processes), the first use starting it, the idle stop, the start with a
// server for sessions placed in it, the root filesystem kept or cloned
// again, a crash, and turning it off.

import Foundation
import Synchronization
import Testing
import VisorContainerCore
import VisorProtocol

@Suite struct EngineTests {
    /// What a test changes as it goes: the settings, the clock, the sessions placed.
    final class Rig: Sendable {
        let root: URL
        let socketFolder: URL
        let programs: URL
        /// The shared folder on this computer: never its own /Volumes/Sessions,
        /// which the tests may be running beside.
        let shared: URL
        let assets: FakeBackend
        let machines = FakeMachines()
        let configuration: Mutex<ContainerEngineConfiguration>
        let clock = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        let placed = Mutex(0)
        let host: Mutex<ContainerHost>

        init(assets: FakeBackend) throws {
            let name = UUID().uuidString.prefix(8)
            root = FileManager.default.temporaryDirectory.appendingPathComponent("container-engine-\(name)", isDirectory: true)
            // A socket's path must be short: not under the long temporary folder.
            socketFolder = URL(fileURLWithPath: "/tmp/vce-\(name)", isDirectory: true)
            programs = root.appendingPathComponent("Linux", isDirectory: true)
            shared = root.appendingPathComponent("shared", isDirectory: true)
            self.assets = assets
            configuration = Mutex(ContainerEngineConfiguration(enabled: true, cpus: 4, memoryGiB: 8, idleMinutes: 30, image: AssetsTests.image,
                                                               relayPort: 7438))
            host = Mutex(ContainerHost(systemVersion: "26.1", isMacOS26OrLater: true, isAppleSilicon: true, virtualizationSupported: true))
            try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
            let server = programs.appendingPathComponent("visor-server")
            try Data("#!/bin/sh\n".utf8).write(to: server)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)
            let wrapper = programs.appendingPathComponent("agent-wrapper")
            try Data("#!/bin/sh\n# agent-wrapper\n".utf8).write(to: wrapper)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
            for name in ["relay-client", "visor-agent-host"] {
                try FileManager.default.createSymbolicLink(atPath: programs.appendingPathComponent(name).path, withDestinationPath: "visor-server")
            }
        }

        var layout: ContainerLayout { layout(ContainerLayout.sessions) }

        func layout(_ container: String) -> ContainerLayout {
            ContainerLayout(root: root.appendingPathComponent("Visor/Containers", isDirectory: true), container: container)
        }

        func engine(name: String = ContainerEngine.name, container: String = ContainerLayout.sessions, sessions: String = "/Volumes/Sessions",
                    sessionsOnHost: String? = nil, driverPort: Int = 7434, authorities: [URL] = [],
                    openFiles: @escaping @Sendable () -> HostOpenFiles? = { nil }, rosetta: @escaping @Sendable () -> RosettaAvailability = { .notSupported },
                    agentPackages: (@Sendable (URL) -> AgentPackageStore)? = nil,
                    devicesPause: Duration = .seconds(3600), tellOwner: @escaping @Sendable (String) -> Void = { _ in },
                    log: @escaping @Sendable (String) -> Void = { _ in }) -> ContainerEngine {
            let layout = layout(container)
            let suffix = name == ContainerEngine.name ? "" : "-a"
            var context = ContainerEngine.Context(
                name: name, host: host.withLock { $0 }, locate: { layout }, linuxPrograms: programs, version: "0.64.7", sessions: sessions,
                sessionsOnHost: sessionsOnHost ?? (sessions.hasPrefix("/Volumes/") ? shared.path : sessions), relaySocket: socketFolder.appendingPathComponent("relay\(suffix).sock"), relayToken: { "relay-secret" },
                driverSocket: socketFolder.appendingPathComponent("driver\(suffix).sock"), driverPort: driverPort,
                authorities: { authorities }, assets: assets,
                pins: AssetsTests.pins(), backend: machines, configuration: { self.configuration.withLock { $0 } },
                placedSessions: { self.placed.withLock { $0 } }, openFiles: openFiles, now: { self.clock.withLock { $0 } },
                log: log, checkTimeout: .seconds(2), checkRetryPause: .milliseconds(10))
            context.rosetta = rosetta
            context.tellOwner = tellOwner
            context.devicesPause = devicesPause
            context.goneWithin = .milliseconds(500)
            context.agentPackages = agentPackages
            return ContainerEngine(context: context)
        }

        func change(_ edit: (inout ContainerEngineConfiguration) -> Void) { configuration.withLock { edit(&$0) } }
        func advance(minutes: Double) { clock.withLock { $0 = $0.addingTimeInterval(minutes * 60) } }

        func remove() {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: socketFolder)
        }
    }

    /// Waited for until it holds, ten seconds at most: how long it takes is
    /// the computer's load. What's expected is checked after.
    func until(_ holds: () async throws -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < end {
            if try await holds() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func rig() async throws -> Rig {
        let assets = FakeBackend(archive: AssetsTests.archive)
        await assets.setDigests(ContainerPins.current.initfs.reference, [ContainerPins.current.initfs.digest])
        await assets.setDigests(AssetsTests.image.reference(), [AssetsTests.image.value])
        return try Rig(assets: assets)
    }

    @Test func itBootsWithNoNetworkSessionsSharedAndTheRelayCarriedIn() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        let status = await engine.start()
        #expect(status.state == .running, "\(status.errors)")
        #expect(status.egress?.hasPrefix("relay-client check passed") == true)
        let machine = try #require(await rig.machines.last)
        let spec = machine.spec
        let layout = rig.layout
        #expect(spec.name == "visor-sessions")
        #expect(spec.cpus == 4 && spec.memoryBytes == 8 << 30)
        #expect(spec.kernel == layout.kernel && spec.initfs == layout.initfs(digest: ContainerPins.current.initfs.digest))
        #expect(spec.rootfs == layout.rootfs)
        #expect(spec.image == AssetsTests.image.reference())
        #expect(spec.shares == [
            ContainerBootSpec.Share(source: rig.shared.path, destination: "/Volumes/Sessions", readOnly: false),
            ContainerBootSpec.Share(source: layout.tools(version: "0.64.7")!.path, destination: "/opt/visor/bin", readOnly: true),
        ])
        // The relay, and the driver link beside it (the same folder).
        #expect(spec.sockets == [ContainerBootSpec.Socket(host: rig.socketFolder.appendingPathComponent("relay.sock").path,
                                                          guest: "/run/agent-proxy/relay.sock"),
                                 ContainerBootSpec.Socket(host: rig.socketFolder.appendingPathComponent("driver.sock").path,
                                                          guest: "/run/visor/driver.sock")])
        #expect(spec.arguments.prefix(7) == ["/opt/visor/bin/relay-client", "run", "--relay", "/run/agent-proxy/relay.sock",
                                             "--forward", "7434=/run/visor/driver.sock", "--"])
        // The root filesystem is the template's clone, and says of which image.
        #expect(try Data(contentsOf: layout.rootfs) == Data(contentsOf: layout.template(image: AssetsTests.image)))
        #expect(try String(contentsOf: layout.rootfsRecord, encoding: .utf8).contains(AssetsTests.image.value))
        // Its egress check, then nothing else.
        #expect(await machine.execs.map(\.arguments) == [["/opt/visor/bin/relay-client", "check"]])
        // The relay and the driver link listen on the host's side.
        #expect(FileManager.default.fileExists(atPath: rig.socketFolder.appendingPathComponent("relay.sock").path))
        #expect(FileManager.default.fileExists(atPath: rig.socketFolder.appendingPathComponent("driver.sock").path))
        // The status, as the API says it.
        #expect(ContainerStatus(json: status.json) == status)
        #expect(status.cpus == 4 && status.memoryGiB == 8 && status.image == AssetsTests.image.value && status.relayPort == 7438)
        _ = await engine.stop()
    }

    /// The admin container: its own name (the VM's, and its agents'
    /// runner), its own folder for its root filesystem and logs (the kernel,
    /// store and template shared), its own sockets; booted beside the
    /// Sessions container, each stopped on its own.
    @Test func anotherContainerHasItsOwnNameFolderAndSockets() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let sessions = rig.engine()
        let admin = rig.engine(name: ContainerEngine.adminName, container: ContainerLayout.admin)
        #expect(await sessions.start().state == .running)
        let status = await admin.start()
        #expect(status.state == .running, "\(status.errors)")
        let spec = try #require(await rig.machines.last).spec
        let layout = rig.layout(ContainerLayout.admin)
        #expect(spec.name == "visor-admin")
        #expect(spec.rootfs == layout.rootfs && layout.rootfs.path.hasSuffix("/Containers/admin/rootfs.ext4"))
        #expect(spec.rootfs != rig.layout.rootfs)
        #expect(spec.kernel == rig.layout.kernel, "the kernel shared")
        #expect(spec.bootLog == layout.bootLog && spec.mainLog.path.contains("/admin/logs/"))
        #expect(spec.sockets.map(\.host) == [rig.socketFolder.appendingPathComponent("relay-a.sock").path,
                                             rig.socketFolder.appendingPathComponent("driver-a.sock").path])
        #expect(FileManager.default.fileExists(atPath: layout.rootfs.path) && FileManager.default.fileExists(atPath: rig.layout.rootfs.path))
        // Stopping one leaves the other running.
        _ = await admin.stop()
        #expect(await sessions.status().state == .running)
        #expect(!FileManager.default.fileExists(atPath: rig.socketFolder.appendingPathComponent("relay-a.sock").path))
        #expect(FileManager.default.fileExists(atPath: rig.socketFolder.appendingPathComponent("relay.sock").path))
        _ = await sessions.stop()
    }

    /// agent-proxy's authorities (GitHub's, Anthropic's): staged, shared
    /// read-only at /opt/visor/trust, each a `.crt` and all one file (Node's
    /// NODE_EXTRA_CA_CERTS, as the server names it), made the guest's system
    /// trust before the egress check; never a key.
    @Test func agentProxysAuthoritiesAreTrustedInIt() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let github = rig.root.appendingPathComponent("ca.pem"), anthropic = rig.root.appendingPathComponent("anthropic-ca.pem")
        let key = rig.root.appendingPathComponent("ca-key.pem")
        try Data("-----BEGIN CERTIFICATE-----\ngithub\n-----END CERTIFICATE-----\n".utf8).write(to: github)
        try Data("-----BEGIN CERTIFICATE-----\nanthropic\n-----END CERTIFICATE-----".utf8).write(to: anthropic)
        try Data("-----BEGIN EC PRIVATE KEY-----\nsecret\n-----END EC PRIVATE KEY-----\n".utf8).write(to: key)
        let engine = rig.engine(authorities: [github, anthropic, key, rig.root.appendingPathComponent("missing.pem")])
        let status = await engine.start()
        #expect(status.state == .running, "\(status.errors)")
        let machine = try #require(await rig.machines.last)
        let trust = rig.layout.trust
        #expect(machine.spec.shares.last == ContainerBootSpec.Share(source: trust.path, destination: "/opt/visor/trust", readOnly: true))
        #expect(ContainerEngine.authoritiesInGuest == "/opt/visor/trust/agent-proxy-ca.pem")
        let staged = try FileManager.default.contentsOfDirectory(atPath: trust.path).sorted()
        #expect(staged == ["agent-proxy-ca.pem", "authority-1.crt", "authority-2.crt"], "no key, nothing missing")
        let bundle = try String(contentsOf: trust.appendingPathComponent("agent-proxy-ca.pem"), encoding: .utf8)
        #expect(bundle.contains("github") && bundle.contains("anthropic") && !bundle.contains("PRIVATE KEY"))
        // Trusted first, then Bazel's Java, then its egress check.
        let execs = await machine.execs.map(\.arguments)
        #expect(execs.count == 3 && execs[1] == ["/opt/visor/bin/visor-agent-host", "bazel-setup"])
        #expect(execs.last == ["/opt/visor/bin/relay-client", "check"])
        #expect(execs.first.map { Array($0.prefix(2)) } == ["/bin/sh", "-c"] && execs.first?.last?.contains("update-ca-certificates") == true)
        _ = await engine.stop()
    }

    /// This computer's own lines for Bazel go in as they are, with no
    /// authorities to trust too.
    @Test func bazelsLinesFromTheSettingsGoIn() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.bazelrc = "build --remote_cache=grpc://cache.example:1\nbuild --noremote_upload_local_results" }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        #expect(await machine.execs.first?.arguments == ["/opt/visor/bin/visor-agent-host", "bazel-setup",
                                                        "build --remote_cache=grpc://cache.example:1\nbuild --noremote_upload_local_results"])
        _ = await engine.stop()
    }

    @Test func withNoAuthoritiesNothingIsTrusted() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        let machine = try #require(await rig.machines.last)
        #expect(!machine.spec.shares.contains { $0.destination == "/opt/visor/trust" })
        #expect(await machine.execs.map(\.arguments) == [["/opt/visor/bin/relay-client", "check"]])
        _ = await engine.stop()
    }

    @Test func theCheckoutsAreSharedOnlyWhereTheSettingsNameAFolder() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.checkouts = "/Volumes/Work" }
        let engine = rig.engine()
        _ = await engine.start()
        let spec = try #require(await rig.machines.last).spec
        #expect(spec.shares.last == ContainerBootSpec.Share(source: "/Volumes/Work", destination: "/Volumes/Work", readOnly: false))
        _ = await engine.stop()
    }

    @Test func offItBootsNothingAndRefusesProcesses() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.enabled = false }
        let engine = rig.engine()
        #expect(await engine.status().state == .off)
        let status = await engine.start()
        #expect(status.state == .off && status.errors.last == ContainerEngineError.off.description)
        await #expect(throws: ContainerEngineError.off) { _ = try await engine.exec(ContainerExec(id: "s1", arguments: ["true"])) }
        #expect(await rig.machines.boots.isEmpty)
    }

    @Test func aMacThatCantRunItIsOff() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.host.withLock { $0.virtualizationSupported = false }
        let engine = rig.engine()
        let status = await engine.start()
        #expect(status.state == .off && !status.canRun)
        #expect(await rig.machines.boots.isEmpty)
    }

    @Test func aFailedEgressCheckIsNoEgressAndRefusesProcesses() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        await rig.machines.setCheckStatus(1)
        let engine = rig.engine()
        let status = await engine.start()
        #expect(status.state == .noEgress)
        #expect(status.egress?.contains("relay-client check ended 1") == true)
        let machine = try #require(await rig.machines.last)
        #expect(await machine.checks == 3, "tried three times")
        await #expect(throws: ContainerEngineError.self) { _ = try await engine.exec(ContainerExec(id: "s1", arguments: ["agent-wrapper"])) }
        #expect(await machine.execs.allSatisfy { $0.arguments.last == "check" }, "no session's process started")
        // Checked again (Settings' Check Again): agent-proxy answers now.
        await rig.machines.setCheckStatus(0)
        #expect(await engine.start().state == .running)
        #expect(await rig.machines.boots.count == 1, "the same container, checked again")
        _ = await engine.stop()
    }

    @Test func aDanglingRelayClientLinkIsNoEgressBeforeAnyBoot() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let link = rig.programs.appendingPathComponent("relay-client")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "relay-client-gone")
        let engine = rig.engine()
        let status = await engine.start()
        #expect(status.state == .noEgress)
        #expect(status.egress?.contains("the relay-client link check failed") == true)
        #expect(status.egress?.contains("dangling") == true)
        #expect(await rig.machines.boots.isEmpty)
        await #expect(throws: ContainerEngineError.self) { _ = try await engine.exec(ContainerExec(id: "s1", arguments: ["true"])) }
    }

    @Test func anAbsoluteRelayClientLinkIsNoEgressToo() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let link = rig.programs.appendingPathComponent("relay-client")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: rig.programs.appendingPathComponent("visor-server").path)
        let status = await rig.engine().start()
        #expect(status.state == .noEgress && status.egress?.contains("absolute") == true)
        #expect(await rig.machines.boots.isEmpty)
    }

    @Test func noRelayPortIsNoEgress() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.relayPort = nil }
        let status = await rig.engine().start()
        #expect(status.state == .noEgress && status.egress?.contains("relay port") == true)
        #expect(await rig.machines.boots.isEmpty)
    }

    @Test func aProcessStartsItOnFirstUseAndIsSignalledAndWaitedOn() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        #expect(await engine.status().state == .stopped)
        let execution = try await engine.exec(ContainerExec(id: "session-1", arguments: ["/opt/visor/bin/agent-wrapper"],
                                                            environment: ["AGENT_ID": "session-1"], workingDirectory: "/Volumes/Sessions/Claude/x"))
        #expect(await engine.status().state == .running)
        #expect(await engine.status().processes == 1)
        #expect(execution.log == rig.layout.log(process: "session-1"))
        let machine = try #require(await rig.machines.last)
        let spec = try #require(await machine.execs.last)
        #expect(spec.environment == ["AGENT_ID": "session-1"] && spec.workingDirectory == "/Volumes/Sessions/Claude/x")
        await #expect(throws: ContainerEngineError.duplicateProcess("session-1")) {
            _ = try await engine.exec(ContainerExec(id: "session-1", arguments: ["true"]))
        }
        try await execution.signal(15)
        #expect(await execution.wait() == 143)
        try await until { await engine.status().processes == 0 }
        #expect(await engine.status().processes == 0)
        _ = await engine.stop()
    }

    @Test func itStopsOnceIdleForTheSettingsMinutes() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.idleMinutes = 10 }
        let engine = rig.engine()
        let execution = try await engine.exec(ContainerExec(id: "s1", arguments: ["sleep", "infinity"]))
        rig.advance(minutes: 60)
        await engine.tick()
        #expect(await engine.status().state == .running, "not idle while something runs in it")
        try await execution.signal(9)
        _ = await execution.wait()
        try await until { await engine.status().processes == 0 }
        rig.advance(minutes: 9)
        await engine.tick()
        #expect(await engine.status().state == .running, "9 of its 10 minutes")
        // A session placed in it keeps it up.
        rig.placed.withLock { $0 = 1 }
        rig.advance(minutes: 5)
        await engine.tick()
        #expect(await engine.status().state == .running)
        rig.placed.withLock { $0 = 0 }
        await engine.tick()
        rig.advance(minutes: 10)
        await engine.tick()
        #expect(await engine.status().state == .stopped)
        #expect(await rig.machines.last?.stopped == true)
        #expect(!FileManager.default.fileExists(atPath: rig.socketFolder.appendingPathComponent("relay.sock").path), "the relay gone with it")
    }

    @Test func aServerStartStartsItForSessionsPlacedInIt() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let idle = rig.engine()
        await idle.serverStarted(idleCheckEvery: .seconds(3600))
        #expect(await idle.status().state == .stopped, "nothing placed in it: not started")
        #expect(await rig.machines.boots.isEmpty)
        rig.placed.withLock { $0 = 2 }
        let engine = rig.engine()
        await engine.serverStarted(idleCheckEvery: .seconds(3600))
        #expect(await engine.status().state == .running)
        #expect(await rig.machines.boots.count == 1)
        _ = await engine.stop()
    }

    /// Rosetta: only when asked for, only at a start, and a Mac without it
    /// starts the container all the same and says so.
    @Test func rosettaIsTheSettingsAndThisMacs() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let mac = Mutex(RosettaAvailability.installed)
        let engine = rig.engine(rosetta: { mac.withLock { $0 } })
        #expect(await engine.start().rosetta == false, "off unless it's turned on")
        rig.change { $0.rosetta = true }
        #expect(await engine.status().rosetta == false, "the running one's")
        #expect(await engine.restart().rosetta == true)
        #expect(await rig.machines.boots.map(\.spec.rosetta) == [false, true])
        #expect(await engine.stop().rosetta == nil)
        for (now, says) in [(RosettaAvailability.notInstalled, "Install Rosetta in Settings"), (.notSupported, "this Mac can't have")] {
            mac.withLock { $0 = now }
            let status = await engine.start()
            #expect(status.state == .running && status.rosetta == false && status.errors.last?.contains(says) == true, "\(status.errors)")
            _ = await engine.stop()
        }
        rig.change { $0.rosetta = false }
        let errors = await engine.status().errors
        #expect(await engine.start().errors == errors, "nothing to say while it's off")
        _ = await engine.stop()
    }

    /// Another size: a new, empty disk of it, at the next start alone, and
    /// kept from then on; the size as it was: the disk as it was.
    @Test func aNewDiskSizeStartsAnEmptyDiskOnce() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        #expect(await engine.start().diskGiB == 64)
        try Data("installed".utf8).write(to: rig.layout.rootfs)
        rig.change { $0.diskGiB = 256 }
        #expect(await engine.status().diskGiB == 64, "the running one's")
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "installed", "not while it runs")
        #expect(await engine.stop().diskGiB == 256, "what it would start with")
        #expect(await engine.start().state == .running)
        let template = rig.layout.template(image: AssetsTests.image, gib: 256)
        #expect(try Data(contentsOf: rig.layout.rootfs) == Data(contentsOf: template))
        try Data("again".utf8).write(to: rig.layout.rootfs)
        _ = await engine.stop()
        _ = await engine.start()
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "again", "kept")
        _ = await engine.stop()
    }

    /// A record without a size in it (none is known of) is the default's:
    /// an update alone never empties a disk.
    @Test func aRecordWithoutASizeKeepsItsDisk() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        try Data("installed".utf8).write(to: rig.layout.rootfs)
        try Data(#"{"image":"\#(AssetsTests.image.value)","template":"template.ext4"}"#.utf8).write(to: rig.layout.rootfsRecord)
        _ = await engine.start()
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "installed")
        _ = await engine.stop()
        #expect(ContainerPins.templateGiB == 64, "the default never moves: every disk kept would go with it")
    }

    @Test func theRootFilesystemIsKeptForTheSameImageAndClonedForANewOne() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        _ = await engine.stop()
        // What an agent installed in it is still there at the next start.
        try Data("installed".utf8).write(to: rig.layout.rootfs)
        _ = await engine.start()
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "installed")
        _ = await engine.stop()
        // A new image: a new clone, of its template.
        let next = ImageDigest("sha256:" + String(repeating: "cd", count: 32))!
        await rig.assets.setDigests(next.reference(), [next.value])
        rig.change { $0.image = next }
        let status = await engine.start()
        #expect(status.state == .running && status.image == next.value)
        #expect(try Data(contentsOf: rig.layout.rootfs) == Data(contentsOf: rig.layout.template(image: next)))
        _ = await engine.stop()
    }

    /// Settings' image: pulled from its own registry with that one's key,
    /// booted by its address; the init filesystem's registry isn't told it.
    @Test func anImageOfAnotherRegistryIsPulledWithItsKey() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let next = ImageDigest("sha256:" + String(repeating: "cd", count: 32))!
        let reference = next.reference(in: "registry.example:5000/team/image")
        await rig.assets.setDigests(reference, [next.value])
        rig.change {
            $0.image = next
            $0.imageRepository = "registry.example:5000/team/image"
        }
        var context = rig.engine().context
        context.imageAccess = { ImageAccess(user: "reader", key: "a-key", authority: nil) }
        let engine = ContainerEngine(context: context)
        let status = await engine.start()
        #expect(status.state == .running && status.image == next.value, "\(status.errors)")
        #expect(await rig.machines.last?.spec.image == reference)
        #expect(await rig.assets.accesses == [reference: "reader a-key"])
        _ = await engine.stop()
        #expect(!"\(ImageAccess(user: "reader", key: "a-key", authority: nil))".contains("a-key"))
    }

    /// An image a person chose, and back: each keeps its own disk, whole. A
    /// release's image after a release's: the old disk goes.
    @Test func goingBackToAnImageBringsItsDiskBack() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        let other = ImageDigest("sha256:" + String(repeating: "cd", count: 32))!, later = ImageDigest("sha256:" + String(repeating: "ef", count: 32))!
        for image in [other, later] { await rig.assets.setDigests(image.reference(), [image.value]) }
        func rootfs() throws -> String { try String(contentsOf: rig.layout.rootfs, encoding: .utf8) }
        func use(_ image: ImageDigest, chosen: Bool) async {
            rig.change {
                $0.image = image
                $0.imageChosen = chosen
            }
            let status = await engine.restart()
            #expect(status.state == .running && status.image == image.value, "\(status.errors)")
        }
        _ = await engine.start()
        try Data("the release's".utf8).write(to: rig.layout.rootfs)
        await use(other, chosen: true)
        #expect(try rootfs().hasPrefix("rootfs "), "empty")
        #expect(rig.layout.keptDisks().map(\.image) == [AssetsTests.image])
        try Data("the other's".utf8).write(to: rig.layout.rootfs)
        await use(AssetsTests.image, chosen: false)
        #expect(try rootfs() == "the release's")
        #expect(rig.layout.keptDisks().map(\.image) == [other])
        await use(other, chosen: true)
        #expect(try rootfs() == "the other's")
        await use(AssetsTests.image, chosen: false)
        await use(later, chosen: false)
        #expect(try rootfs().hasPrefix("rootfs "))
        #expect(rig.layout.keptDisks().map(\.image) == [other], "an update's old disk isn't kept, a chosen image's is")
        try rig.layout.keptDisks().first?.delete()
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.layout.keptFolder.path).isEmpty)
        _ = await engine.stop()
    }

    /// Another size of a chosen image's disk: the one it had goes, as
    /// Settings' question says; another image's, set aside, stays.
    @Test func anotherSizeOfAChosenImageDoesNotSetItsDiskAside() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        let other = ImageDigest("sha256:" + String(repeating: "cd", count: 32))!
        await rig.assets.setDigests(other.reference(), [other.value])
        _ = await engine.start()
        try Data("the release's".utf8).write(to: rig.layout.rootfs)
        rig.change {
            $0.image = other
            $0.imageChosen = true
        }
        #expect(await engine.restart().image == other.value)
        try Data("the other's".utf8).write(to: rig.layout.rootfs)
        rig.change { $0.diskGiB = 256 }
        let status = await engine.restart()
        #expect(status.state == .running && status.diskGiB == 256, "\(status.errors)")
        #expect(try Data(contentsOf: rig.layout.rootfs) == Data(contentsOf: rig.layout.template(image: other, gib: 256)))
        let kept = rig.layout.keptDisks()
        #expect(kept.map(\.image) == [AssetsTests.image])
        #expect(try kept.map { try String(contentsOf: $0.file, encoding: .utf8) } == ["the release's"])
        _ = await engine.stop()
    }

    /// An image that can't be had (a wrong key, another digest) stops nothing.
    @Test func anImageThatCannotBeHadLeavesTheRunningContainer() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        try Data("installed".utf8).write(to: rig.layout.rootfs)
        let machine = await rig.machines.last
        let wrong = ImageDigest("sha256:" + String(repeating: "cd", count: 32))!
        rig.change {
            $0.image = wrong
            $0.imageChosen = true
        }
        let status = await engine.restart()
        #expect(status.state == .running && status.image == AssetsTests.image.value && status.held == nil)
        #expect(status.errors.last?.contains("still running as it was") == true)
        #expect(await machine?.stopped == false)
        #expect(await rig.machines.boots.count == 1)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "installed")
        // Stopped, it doesn't start on it either, and its disk is untouched.
        _ = await engine.stop()
        #expect(await engine.start().state == .stopped)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "installed")
        rig.change {
            $0.image = AssetsTests.image
            $0.imageChosen = false
        }
        #expect(await engine.start().state == .running)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "installed")
        _ = await engine.stop()
    }

    /// Too little room for a second disk: refused before anything stops or is
    /// fetched. One that comes back needs none.
    @Test func aSecondDiskNeedsRoom() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let free = Mutex(29 << 30)
        var context = rig.engine().context
        context.freeBytes = { _ in free.withLock { $0 } }
        let engine = ContainerEngine(context: context)
        _ = await engine.start()
        let other = ImageDigest("sha256:" + String(repeating: "cd", count: 32))!
        await rig.assets.setDigests(other.reference(), [other.value])
        rig.change {
            $0.image = other
            $0.imageChosen = true
        }
        let status = await engine.restart()
        #expect(status.state == .running && status.image == AssetsTests.image.value)
        #expect(status.errors.last?.contains("30 GiB free on the Visor volume, and 29.0 GiB is") == true, "\(status.errors)")
        #expect(await !rig.assets.pulls.contains(other.reference()))
        free.withLock { $0 = 30 << 30 }
        let restarted = await engine.restart()
        #expect(restarted.image == other.value && restarted.errors.isEmpty, "an earlier refusal isn't shown once it's done")
        free.withLock { $0 = 0 }
        rig.change {
            $0.image = AssetsTests.image
            $0.imageChosen = false
        }
        #expect(await engine.restart().image == AssetsTests.image.value)
        _ = await engine.stop()
    }

    /// No image set in Settings: a restart, and a release's new image, take the
    /// steps they always did, however little room there is.
    @Test func withNoImageSetNothingIsDifferent() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let log = Mutex<[String]>([])
        var context = rig.engine(log: { line in log.withLock { $0.append(line) } }).context
        context.freeBytes = { _ in 0 }
        context.imageAccess = { nil }
        let engine = ContainerEngine(context: context)
        _ = await engine.start()
        let once = await rig.assets.pulls
        try Data("installed".utf8).write(to: rig.layout.rootfs)
        log.withLock { $0 = [] }
        #expect(await engine.restart().state == .running)
        #expect(log.withLock { $0.first } == "container visor-sessions: stopping (restarted)", "stopped first, with nothing looked for before")
        #expect(await rig.assets.pulls == once + once)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8) == "installed")
        _ = await engine.stop()
        // A release's new image is met by a new server: at a start.
        let later = ImageDigest("sha256:" + String(repeating: "ef", count: 32))!
        await rig.assets.setDigests(later.reference(), [later.value])
        rig.change { $0.image = later }
        #expect(await engine.start().state == .running)
        #expect(try String(contentsOf: rig.layout.rootfs, encoding: .utf8).hasPrefix("rootfs "))
        #expect(rig.layout.keptDisks().isEmpty && !FileManager.default.fileExists(atPath: rig.layout.keptFolder.path))
        #expect(await rig.assets.accesses.isEmpty)
        _ = await engine.stop()
    }

    @Test func itsMainProcessEndingStopsIt() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        let execution = try await engine.exec(ContainerExec(id: "s1", arguments: ["sleep", "infinity"]))
        await rig.machines.last?.crash(70)
        #expect(await execution.wait() == 137)
        // Its process ends in the middle of the stop, which has its disk and its VM still to see to.
        try await until { await engine.status().state == .stopped }
        let status = await engine.status()
        #expect(status.state == .stopped && status.processes == 0)
        #expect(status.errors.last?.contains("ended with 70") == true)
        // Its next use starts it again.
        _ = try await engine.exec(ContainerExec(id: "s2", arguments: ["true"]))
        #expect(await rig.machines.boots.count == 2)
        _ = await engine.stop()
    }

    @Test func turnedOffItIsStopped() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        rig.change { $0.enabled = false }
        await engine.configurationChanged()
        #expect(await engine.status().state == .off)
        #expect(await rig.machines.last?.stopped == true)
    }

    /// New CPUs and memory (`PUT /api/settings`): the running container
    /// isn't stopped for them and says what it runs with; they're taken at
    /// its next start, and said while it's stopped.
    @Test func newCPUsAndMemoryAreTakenAtTheNextStart() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        _ = await engine.start()
        rig.change {
            $0.cpus = 10
            $0.memoryGiB = 24
        }
        await engine.configurationChanged()
        let running = await engine.status()
        #expect(running.state == .running && running.cpus == 4 && running.memoryGiB == 8, "not resized")
        #expect(await rig.machines.boots.count == 1)
        #expect(await rig.machines.last?.stopped == false, "not restarted")
        _ = await engine.stop()
        let stopped = await engine.status()
        #expect(stopped.cpus == 10 && stopped.memoryGiB == 24, "what it would start with now")
        let started = await engine.start()
        #expect(started.state == .running && started.cpus == 10 && started.memoryGiB == 24)
        let machine = try #require(await rig.machines.last)
        #expect(machine.spec.cpus == 10 && machine.spec.memoryBytes == 24 << 30)
        _ = await engine.stop()
    }

    @Test func twoStartsAtOnceBootOnce() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        async let first = engine.start()
        async let second = engine.start()
        let both = await [first, second]
        #expect(both.allSatisfy { $0.state == .running })
        #expect(await rig.machines.boots.count == 1)
        _ = await engine.stop()
    }

    @Test func aFailedBootIsStoppedWithItsError() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        await rig.machines.setFailBoot(true)
        let engine = rig.engine()
        let status = await engine.start()
        #expect(status.state == .stopped && status.errors.last == "the fake VM wouldn't boot")
        #expect(!FileManager.default.fileExists(atPath: rig.socketFolder.appendingPathComponent("relay.sock").path))
    }

    @Test func aProcessLogsUnderItsIdSafely() {
        let layout = ContainerLayout(root: URL(fileURLWithPath: "/c/Visor"))
        #expect(layout.log(process: "session-1").path == "/c/Visor/sessions/logs/session-1.log")
        #expect(layout.log(process: "../x/y").path == "/c/Visor/sessions/logs/_.._x_y.log")
    }
}

// That a container gets only the devices it needs (docs/containers.md, "Its
// devices"), checked in a real one: part of every run, and with
// `--devices <folder>` a run of its own, which may stand beside a Visor in
// use. That one:
//
// - keeps everything in the folder given, which it makes and deletes: a new
//   one right in /private/tmp, refused when it's already there;
// - shares nothing else with its container: neither Sessions nor Sources;
// - has a name and a loopback port of its own, never one of Visor's, even
//   while Visor isn't running;
// - lets it out nowhere: its relay's end (ClosedRelay) answers its start's
//   check and refuses the rest;
// - starts no Visor server, no agent and no agent-proxy;
// - is over in 20 minutes at the most, and cleans up when it's told to
//   stop (SIGINT, SIGTERM, SIGHUP) as at its end.

import ClosedRelay
import Darwin
import Foundation
import VisorAgentProxy
import VisorContainer
import VisorContainerCore
import VisorServer

extension ContainerCheck {
    static let deviceMinutes = 20

    /// The folder of a `--devices` run, or why it isn't one.
    static func deviceFolder(_ path: String) -> Result<URL, CheckError> {
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        guard path == "/private/tmp/\(name)" || path == "/tmp/\(name)", !name.hasPrefix("."),
              !name.isEmpty, name.count <= 40, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            return .failure(CheckError("--devices takes a new folder right in /private/tmp, its name of letters, digits and dashes"))
        }
        let folder = URL(fileURLWithPath: "/private/tmp/\(name)", isDirectory: true)
        var info = stat()
        guard lstat(folder.path, &info) != 0, errno == ENOENT else { return .failure(CheckError("\(folder.path) is already there: nothing was started")) }
        return .success(folder)
    }

    /// `--devices`: its exit status.
    static func runDevices(_ options: ContainerCheckOptions, folder: URL) async -> Int32 {
        guard ContainerHost.current.canRunContainer || options.rehearse else { return refuse("this Mac can't run a container") }
        say("this Mac can run a container: \(ContainerHost.current.canRunContainer); looking at its disk and memory")
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: "/private/tmp"))?[.systemFreeSize].flatMap { ($0 as? NSNumber)?.intValue } ?? 0
        guard free >= 40 << 30 else { return refuse("/private/tmp has \(free >> 30) GiB free, and it wants 40") }
        let memory = HostMemory.availableBytes ?? 0
        guard memory >= UInt64(options.memoryGiB + 4) << 30 else { return refuse("\(memory >> 30) GiB of memory are free, and it wants \(options.memoryGiB + 4)") }
        // Far from every port Visor has or would choose.
        guard let relay = ClosedRelay.listening(on: 47_400..<47_499, container: ClosedRelay.devicesCheck, log: { say("relay's end: \($0)") }) else {
            return refuse("no port is free from 47400 to 47498")
        }
        let port = relay.port

        // Making it is what makes it this run's: it fails when it's there.
        guard mkdir(folder.path, 0o700) == 0 else { return refuse("\(folder.path) couldn't be made (\(String(cString: strerror(errno))))") }
        say("pid \(getpid()), everything in \(folder.path), loopback port \(port); to stop it: kill -INT \(getpid())")
        say("looking for Visor's own containers")
        let others = OtherContainers.look()
        say(others.words)
        relay.start()
        let engine = deviceEngine(options, folder: folder, port: port, token: relay.token)

        /// The container stopped (its VM ends with this process anyway),
        /// then the folder deleted.
        @Sendable func end() async {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { _ = await engine.stop() }
                group.addTask { try? await Task.sleep(for: .seconds(30)) }
                await group.next()
                group.cancelAll()
            }
            relay.stop()
            do {
                try FileManager.default.removeItem(at: folder)
                say("stopped, and \(folder.path) deleted")
            } catch {
                say("stopped, but \(folder.path) is left: \(error)")
            }
        }

        let (stops, told) = AsyncStream.makeStream(of: String.self)
        let sources = [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { @Sendable in told.yield("told to stop") }
            source.resume()
            return source
        }
        defer { sources.forEach { $0.cancel() } }
        let watch = Task {
            for await why in stops {
                say("FAILED: \(why)")
                await end()
                say(OtherContainers.look().words)
                exit(130)
            }
        }
        let limit = Task {
            try await Task.sleep(for: .seconds(deviceMinutes * 60))
            told.yield("it wasn't done after \(deviceMinutes) minutes")
        }
        var checks = Checks()
        await deviceRun(engine, folder: folder, rehearsal: options.rehearse ? relay : nil, &checks)
        limit.cancel()
        watch.cancel()
        await end()
        let after = OtherContainers.look()
        say(after.words)
        // The same processes: neither ended, nor was one started again.
        if !others.running.isEmpty { checks.record("Visor's own containers run on as before", after == others) }
        say(checks.summary)
        return checks.failed.isEmpty ? 0 : 1
    }

    private static func deviceEngine(_ options: ContainerCheckOptions, folder: URL, port: Int, token: String) -> ContainerEngine {
        let images = ContainerizationBackend()
        let layout = ContainerLayout(root: folder.appendingPathComponent("Containers", isDirectory: true))
        var configuration = ContainerEngineConfiguration(enabled: true, cpus: options.cpus, memoryGiB: options.memoryGiB, idleMinutes: 60,
                                                         image: options.image, relayPort: port)
        configuration.rosetta = RosettaAvailability.current == .installed
        let settings = configuration
        var context = ContainerEngine.Context(
            name: ClosedRelay.devicesCheck, host: .current, locate: { layout }, linuxPrograms: options.linux, version: "devices",
            sessions: folder.appendingPathComponent("sessions", isDirectory: true).path,
            relaySocket: folder.appendingPathComponent("run/relay.sock"), relayToken: { token },
            // Nothing listens there, and nothing in it dials.
            driverPort: 47_499, assets: images, backend: ContainerizationMachines(images: images), configuration: { settings }, log: { say($0) })
        context.rosetta = { .current }
        // Visor waits for its sessions to start; here there are none.
        context.devicesPause = .seconds(1)
        return ContainerEngine(context: context)
    }

    private static func deviceRun(_ engine: ContainerEngine, folder: URL, rehearsal: ClosedRelay?, _ checks: inout Checks) async {
        // What it would share, before it starts: this run's own folder alone.
        let shared = engine.sharedFolderPairs(engine.context.configuration()).map(\.host)
        guard shared == [folder.path + "/sessions"] else {
            checks.fail("it shares this run's folder alone", "\(shared); not started")
            return
        }
        do {
            try FileManager.default.createDirectory(atPath: shared[0], withIntermediateDirectories: true)
        } catch {
            checks.fail("its shared folder made", "\(error)")
            return
        }
        if let rehearsal {
            // All but the container: its start's question, asked from here.
            let socket = folder.appendingPathComponent("run/relay.sock")
            let relay = HostRelay(socketPath: socket.path, port: rehearsal.port, lease: engine.context.name, token: { rehearsal.token })
            do {
                try FileManager.default.createDirectory(at: socket.deletingLastPathComponent(), withIntermediateDirectories: true)
                try relay.start()
            } catch {
                return checks.fail("the rehearsal's relay", "\(error)")
            }
            let answer = RelayHealthCheck.run(path: socket.path)
            relay.stop()
            return checks.record("a rehearsal, no container started: \(answer.line)", answer.ok)
        }
        say("starting \(engine.context.name)")
        let started = Date()
        let status = await engine.start()
        checks.record("it starts (\(Int(Date().timeIntervalSince(started))) s): \(status.state.rawValue); \(status.errors.joined(separator: "; "))",
                      status.state == .running)
        guard status.state == .running else { return }
        await deviceChecks(engine, &checks)

        let works = await exec(engine, "works", ["/bin/sh", "-c", """
            cd /tmp && echo x > /dev/null && [ "$(head -c 4 /dev/urandom | wc -c)" = 4 ] && [ "$(head -c 4 /dev/zero | wc -c)" = 4 ] && echo devices
            python3 -c 'import os, pty; a, b = pty.openpty(); print("terminal" if os.isatty(b) else "none")'
            git init -q visor-check && git -C visor-check status >/dev/null && echo git
            bwrap --ro-bind / / --dev /dev --unshare-all sh -c 'echo x > /dev/null' && echo sandbox
            mkfifo pipe && echo pipe
            """])
        checks.record("what programs need works: \(works.output)", works.output == "devices | terminal | git | sandbox | pipe")
        let share = await exec(engine, "share", ["/bin/sh", "-c", "echo hello > '\(shared[0])/from-the-guest'"])
        let said = try? String(contentsOfFile: shared[0] + "/from-the-guest", encoding: .utf8)
        checks.record("the shared folder works", share.status == 0 && said == "hello\n")
        if engine.context.configuration().rosetta {
            // A program made for Intel that does nothing but end with 42.
            let intel = await exec(engine, "intel", ["/bin/sh", "-c", "echo \(intelProgram) | base64 -d > /tmp/intel && chmod +x /tmp/intel && /tmp/intel"])
            checks.record("a program made for Intel runs: ended \(intel.status) \(intel.output)", intel.status == 42)
        } else {
            say("not checked: a program made for Intel (this Mac has no Rosetta)")
        }

        // Visor's own look, as it goes after each start.
        let usual = "container: no devices in it but the usual"
        for _ in 0..<135 where !Self.said.withLock({ $0.contains(usual) }) { try? await Task.sleep(for: .seconds(1)) }
        checks.record("the look after a start finds nothing but the usual", Self.said.withLock { $0.contains(usual) })
    }

    /// The devices it needs and no others, and that it stays so.
    static func deviceChecks(_ engine: ContainerEngine, _ checks: inout Checks) async {
        // 1:3 is /dev/null's: what opens under a covered name.
        let covers = await exec(engine, "devices-covered", ["/bin/sh", "-c", "stat -c %t:%T /dev/vda /dev/vdb /dev/loop0 | sort -u"])
        checks.record("what it doesn't need is covered: \(covers.output)", covers.output == "1:3")
        let kept = await exec(engine, "devices-kept", ["/bin/sh", "-c", """
            umount /dev/loop0 && echo lifted
            unshare -Urm umount /dev/loop0 && echo lifted in a user namespace
            rm /dev/loop0 && echo removed
            mknod /root/visor-check-device c 1 3 && echo made
            unshare -Urm mknod /root/visor-check-device c 1 3 && echo made in a user namespace
            stat -c %t:%T /dev/loop0
            """])
        let lines = kept.output.components(separatedBy: " | ")
        checks.record("and stays covered: \(kept.output)",
                      lines.last == "1:3" && !lines.contains { $0.hasPrefix("lifted") || $0.hasPrefix("removed") || $0.hasPrefix("made") })
        let mounted = await exec(engine, "devices-disk", ["/bin/sh", "-c", "grep ' / ' /proc/self/mounts"])
        checks.record("its disk holds no devices: \(mounted.output)", mounted.output.contains("nodev"))
        let rights = await exec(engine, "devices-rights", ["/bin/sh", "-c", "cat /proc/[0-9]*/status | grep CapBnd | sort -u | cut -f2"])
        let sets = rights.output.components(separatedBy: " | ").map { UInt64($0, radix: 16) }
        checks.record("its processes make none: \(rights.output)", !sets.isEmpty && sets.allSatisfy { $0.map { $0 & (1 << 27) == 0 } ?? false })
        let left = await exec(engine, "devices-left", ["/bin/sh", "-c", ContainerDevices.listing(seconds: 60)])
        let found = ContainerEngine.devices(said: left.output.replacingOccurrences(of: " | ", with: "\n"))
        checks.record("a look at its devices: \(found.joined(separator: "; "))", found == ["no devices in it but the usual"])
    }

    private static let intelProgram = "f0VMRgIBAQAAAAAAAAAAAAIAPgABAAAAeABAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAEAAOAABAAAAAAAAAAEAAAAFAAAAAAAAAAAAAAAAAEAA"
        + "AAAAAAAAQAAAAAAAhAAAAAAAAACEAAAAAAAAAAAQAAAAAAAAvyoAAAC4PAAAAA8F"

    private static func refuse(_ why: String) -> Int32 {
        FileHandle.standardError.write(Data("container: \(why): nothing was started\n".utf8))
        return 2
    }
}

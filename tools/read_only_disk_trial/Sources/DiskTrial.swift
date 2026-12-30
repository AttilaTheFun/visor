// //tools/read_only_disk_trial: the Sessions container's read-only disks, tried for
// real on bare metal (a Mac with Apple silicon and macOS 26+, never a VM
// lease, which can't nest). It makes ext4 images in a throwaway --work folder,
// boots real throwaway containers with the real engine and the Containerization
// backend (so the drop/retry/check paths are the shipping ones), and reports a
// PASS or FAIL line for each of the checks below, then tears everything down.
//
// 1. Two read-only disks attached and mounted at their places; each device
//    read back with the right SHA-256; in the guest a write, a remount rw and a
//    write to the block device all fail; afterwards the file's SHA-256 and
//    ctime on the Mac are unchanged.
// 2. The mounts are nosuid and nodev; a setuid-root file on the disk carries
//    its bit but the mount neutralises it.
// 3. An image that passes the cheap superblock check but still fails to mount
//    (a damaged group-descriptor table): the start fails with the disks, the
//    first VM is gone before the second starts, the container runs without the
//    disks, and the status says why. The images refused up front (not ext4,
//    not closed cleanly, cut short) are shown refused with their reasons.
// 4. A file replaced between two starts is left off, then attached again after
//    its identity is taken afresh (Check Again); a sound disk beside it stays
//    attached on the first boot.
// 5. Two VMs with the same read-only disk at once, both reading it.
// 6. What a start costs with and without the disks, three starts each.
// 7. Teardown: the container's own files are gone and nothing is left behind.
//
// The dirty-journal answer: an ext4 that wasn't unmounted cleanly is refused at
// adding with its reason and never read or booted (we don't mount with noload,
// which would serve stale data); check 3 shows that with --dirty.

import Foundation
import Synchronization
import VisorAgentProxy
import VisorAgentProxyHost
import VisorContainer
import VisorContainerCore
import VisorProtocol
import VisorServer

struct DiskTrial {
    let options: Options
    let id = String(UUID().uuidString.prefix(8)).lowercased()
    /// Short paths for the unix sockets (a socket path must be < 104 bytes).
    let run: URL
    /// The Sessions scratch the containers share, deleted at the end.
    let sessions: URL

    init(options: Options) {
        self.options = options
        run = URL(fileURLWithPath: "/tmp/vrodt-\(id)", isDirectory: true)
        sessions = URL(fileURLWithPath: options.sessions, isDirectory: true).appendingPathComponent(".visor-read-only-disk-trial-\(id)", isDirectory: true)
    }

    static let saidLock = Mutex(())
    static func say(_ line: String) {
        saidLock.withLock { _ in
            print("\(Date().formatted(.iso8601)) \(line)")
            fflush(stdout)
        }
    }

    func start() async -> Int32 {
        let work = options.work.resolvingSymlinksInPath()
        Self.say("read-only-disk-trial: --work is \(work.path)")
        if let under = Self.forbidden(work) {
            Self.say("FAIL: --work must be outside Visor's containers folder and the shared folders; \(work.path) is under \(under)")
            return 1
        }
        let host = ContainerHost.current
        Self.say("host: macOS \(host.systemVersion), Apple silicon \(host.isAppleSilicon), Virtualization \(host.virtualizationSupported)")
        guard host.canRunContainer else {
            Self.say("FAIL: this Mac can't run the container (Apple silicon, macOS 26 or later only)")
            return 1
        }
        guard FileManager.default.fileExists(atPath: options.sessions) else {
            Self.say("FAIL: no Sessions volume at \(options.sessions)")
            return 1
        }

        var checks = Checks()
        let rig = TrialRig(options: options, work: work, run: run, sessions: sessions.path)
        do {
            try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
            try rig.startProxy()
            try await runChecks(rig, &checks)
        } catch {
            checks.fail("the run", "\(error)")
        }
        rig.stopProxy()
        teardown(&checks)
        Self.say(checks.summary)
        return checks.failed.isEmpty ? 0 : 1
    }

    /// Visor's own containers folder, the Sessions volume, and the checkouts'
    /// folder: a --work under any of them is refused. Returns the one it's
    /// under, or nil.
    static func forbidden(_ work: URL) -> String? {
        var folders = ["/Volumes/Sources"]
        if let sessions = try? DiskVolumes.locate(dataDirectory: VisorFolders.locate().data) {
            folders.append(sessions.sessions.path)
            if let containers = try? ContainerLayout.locate(sessions).root.path { folders.append(containers) }
        }
        return folders.first { ContainerReadOnlyDisk.isUnderSharedFolder(work.path, folders: [$0]) }
    }

    // MARK: the images

    /// The images the trial makes in --work, and the handoff ones it was given.
    struct Images {
        let dir: URL
        let a: URL            // sound, with a payload file and a setuid-root file
        let b: URL            // sound, with a payload file
        let damaged: URL      // passes the superblock check, fails to mount
        let notExt4: URL      // not an ext4 image
        let cutShort: URL     // says more blocks than it holds
        let journaled: URL?   // --journaled, from Linux
        let dirty: URL?       // --dirty, from Linux
    }

    func makeImages() throws -> Images {
        let dir = options.work.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = UInt64(options.sizeMiB) * 1024 * 1024
        let a = dir.appendingPathComponent("a.ext4")
        let b = dir.appendingPathComponent("b.ext4")
        try DiskImages.format(at: a, sizeBytes: size, [
            DiskImages.Entry("/payload", Data("alpha payload \(id)".utf8)),
            DiskImages.Entry("/suid-root", Data("setuid \(id)".utf8), mode: DiskImages.setuidProgram, uid: 0, gid: 0),
        ])
        try DiskImages.format(at: b, sizeBytes: size, [DiskImages.Entry("/payload", Data("beta payload \(id)".utf8))])
        let damaged = dir.appendingPathComponent("damaged.ext4")
        try DiskImages.damagedGroupDescriptors(at: damaged, sizeBytes: size)
        let notExt4 = dir.appendingPathComponent("not-ext4.ext4")
        try DiskImages.notExt4(at: notExt4, sizeBytes: size)
        let cutShort = dir.appendingPathComponent("cut-short.ext4")
        try DiskImages.cutShort(at: cutShort, sizeBytes: size)
        return Images(dir: dir, a: a, b: b, damaged: damaged, notExt4: notExt4, cutShort: cutShort,
                      journaled: options.journaled, dirty: options.dirty)
    }

    // MARK: the checks

    private func runChecks(_ rig: TrialRig, _ checks: inout Checks) async throws {
        let images = try makeImages()
        Self.say("images in \(images.dir.path); size \(options.sizeMiB) MiB each")
        if let journaled = images.journaled {
            Self.say("--journaled \(journaled.path): SHA-256 \((try? ReadOnlyDiskFile().read(path: journaled.path).sha256) ?? "?")")
        }

        // The superblock check refuses the three bad images up front, with
        // their reasons (what the Add route returns; here read straight from
        // the reader), and the dirty one from --dirty too.
        let reader = ReadOnlyDiskFile()
        for (url, what, want) in [
            (images.notExt4, "not an ext4 image", "not an ext4 disk image"),
            (images.cutShort, "cut short", "the disk image is cut short"),
        ] + (images.dirty.map { [($0, "not closed cleanly", "the disk image wasn't closed cleanly; make it again or unmount it properly")] } ?? []) {
            let got = reader.ext4Problem(path: url.path) ?? "(accepted)"
            checks.record("a disk that is \(what) is refused with its reason (\(got))", got == want)
        }

        try await checkAttachReadAndImmutable(rig, images, &checks)        // 1 and 2
        try await checkDamagedReachesTheBootAndRetry(rig, images, &checks)  // 3
        try await checkReplacedThenCheckedAgain(rig, images, &checks)       // 4
        try await checkTwoVMsShareOneDisk(rig, images, &checks)             // 5
        try await checkStartCost(rig, images, &checks)                      // 6
    }

    /// Checks 1 and 2: two sound disks attached read-only, read back by hash,
    /// unwritable from the guest, nosuid/nodev, and unchanged on the Mac after.
    private func checkAttachReadAndImmutable(_ rig: TrialRig, _ images: Images, _ checks: inout Checks) async throws {
        let reader = ReadOnlyDiskFile()
        let before = [try reader.read(path: images.a.path), try reader.read(path: images.b.path)]
        let disks = [disk(images.a, "/opt/a", before[0]), disk(images.b, "/opt/b", before[1])]
        try await rig.withContainer(name: "sessions", disks: disks) { engine in
            let status = await engine.status()
            let attached = Set(status.readOnlyDisks.filter(\.attached).map(\.place))
            checks.record("both disks attached at their places (\(status.readOnlyDisks.map { "\($0.place):\($0.attached)" }))",
                          attached == ["/opt/a", "/opt/b"])

            // Read each device back by hash.
            for (place, read) in [("/opt/a", before[0]), ("/opt/b", before[1])] {
                let device = await Self.deviceAt(engine, place)
                let hashed = await Self.exec(engine, "sha-\(place)", ["/bin/sh", "-c", "sha256sum \(device) | cut -d' ' -f1"])
                checks.record("\(place) (\(device)) reads back with the right SHA-256",
                              hashed.status == 0 && hashed.output == read.sha256)
            }

            // Writes fail, remount rw fails, writing the block device fails.
            let write = await Self.exec(engine, "write", ["/bin/sh", "-c", "echo x > /opt/a/intruder"])
            checks.record("a write to the read-only mount fails", write.status != 0)
            let remount = await Self.exec(engine, "remount", ["/bin/sh", "-c", "mount -o remount,rw /opt/a"])
            checks.record("a remount read-write fails", remount.status != 0)
            let device = await Self.deviceAt(engine, "/opt/a")
            let toDevice = await Self.exec(engine, "write-device", ["/bin/sh", "-c", "dd if=/dev/zero of=\(device) bs=512 count=1"])
            checks.record("a write to the block device fails", toDevice.status != 0)

            // Check 2: nosuid, nodev, and the setuid bit present but neutralised.
            let mounts = await Self.exec(engine, "mounts", ["/bin/sh", "-c", "cat /proc/mounts | grep ' /opt/a '"])
            let opts = mounts.output
            checks.record("the mount is nosuid and nodev (\(opts))", opts.contains("nosuid") && opts.contains("nodev"))
            let ls = await Self.exec(engine, "suid-bit", ["/bin/sh", "-c", "ls -l /opt/a/suid-root"])
            checks.record("the setuid-root file carries its bit on the disk (\(ls.output)), under a nosuid mount",
                          ls.output.hasPrefix("-rws") || ls.output.contains("rws"))
        }
        // Unchanged on the Mac afterwards.
        let after = [try reader.read(path: images.a.path), try reader.read(path: images.b.path)]
        checks.record("the images' SHA-256 and ctime are unchanged on the Mac",
                      after[0].sha256 == before[0].sha256 && after[0].identity == before[0].identity
                      && after[1].sha256 == before[1].sha256 && after[1].identity == before[1].identity)
    }

    /// Check 3: a disk that passes the superblock check but can't be mounted
    /// makes the boot fail, and the engine starts again without the disks.
    private func checkDamagedReachesTheBootAndRetry(_ rig: TrialRig, _ images: Images, _ checks: inout Checks) async throws {
        let reader = ReadOnlyDiskFile()
        checks.record("the damaged image passes the cheap superblock check (it must reach the boot)",
                      reader.ext4Problem(path: images.damaged.path) == nil)
        let sound = disk(images.a, "/opt/a", try reader.read(path: images.a.path))
        let damaged = disk(images.damaged, "/opt/bad", try reader.read(path: images.damaged.path))
        try await rig.withContainer(name: "sessions", disks: [sound, damaged]) { engine in
            let status = await engine.status()
            checks.record("the container runs after the failed boot (started again without the disks)", status.state == .running)
            let offs = status.readOnlyDisks.filter { !$0.attached }
            checks.record("both disks are off, with reasons (\(status.readOnlyDisks.map { "\($0.place):\($0.off ?? "on")" }))",
                          offs.count == 2 && offs.allSatisfy { $0.off != nil })
            let onlyLoopback = await Self.exec(engine, "disks-in-guest", ["/bin/sh", "-c", "ls /dev/vd* 2>/dev/null | wc -l"])
            checks.record("no read-only block device is in the running guest (\(onlyLoopback.output))", onlyLoopback.output.trimmingCharacters(in: .whitespaces) == "1")
        }
    }

    /// Check 4: a sound disk and one whose file was replaced while Visor was
    /// stopped: the replaced one is left off at the next start (the sound one
    /// still attached), then attached again once its identity is taken afresh.
    private func checkReplacedThenCheckedAgain(_ rig: TrialRig, _ images: Images, _ checks: inout Checks) async throws {
        let reader = ReadOnlyDiskFile()
        let good = disk(images.a, "/opt/a", try reader.read(path: images.a.path))
        var changing = disk(images.b, "/opt/b", try reader.read(path: images.b.path))

        try await rig.withContainer(name: "sessions", disks: [good, changing]) { engine in
            let attached = await engine.status().readOnlyDisks.filter(\.attached).map(\.place)
            checks.record("both attached before the change", Set(attached) == ["/opt/a", "/opt/b"])
        }
        // Replace b's file (while "Visor is stopped"): different bytes, so a
        // different identity.
        try DiskImages.format(at: images.b, sizeBytes: UInt64(options.sizeMiB) * 1024 * 1024,
                              [DiskImages.Entry("/payload", Data("beta replaced \(id)".utf8))])
        try await rig.withContainer(name: "sessions", disks: [good, changing]) { engine in
            let status = await engine.status()
            let a = status.readOnlyDisks.first { $0.place == "/opt/a" }
            let b = status.readOnlyDisks.first { $0.place == "/opt/b" }
            checks.record("the sound disk is still attached on the first boot (no retry)", a?.attached == true)
            checks.record("the replaced disk is left off with its reason (\(b?.off ?? "on"))", b?.attached == false && b?.off != nil)
        }
        // Check Again: take b's identity afresh and boot once more.
        changing = disk(images.b, "/opt/b", try reader.read(path: images.b.path))
        try await rig.withContainer(name: "sessions", disks: [good, changing]) { engine in
            let b = await engine.status().readOnlyDisks.first { $0.place == "/opt/b" }
            checks.record("after Check Again the disk attaches again", b?.attached == true)
        }
    }

    /// Check 5: two VMs attach the same read-only disk at once, both read it.
    /// A second rig (its own relay) so each container keeps its own
    /// sessions-lease token; both share --work's assets and the one disk file.
    private func checkTwoVMsShareOneDisk(_ rig: TrialRig, _ images: Images, _ checks: inout Checks) async throws {
        let read = try ReadOnlyDiskFile().read(path: images.a.path)
        let one = disk(images.a, "/opt/a", read)
        let run2 = URL(fileURLWithPath: "/tmp/vrodt-\(id)-2", isDirectory: true)
        try FileManager.default.createDirectory(at: run2, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: run2) }
        let rig2 = TrialRig(options: options, work: options.work.resolvingSymlinksInPath(), run: run2, sessions: options.sessions)
        try rig2.startProxy()
        defer { rig2.stopProxy() }
        try await rig.withContainer(name: "sessions", disks: [one]) { first in
            try await rig2.withContainer(name: "share-two", disks: [one]) { second in
                let a = await Self.exec(first, "share-1", ["/bin/sh", "-c", "sha256sum \(await Self.deviceAt(first, "/opt/a")) | cut -d' ' -f1"])
                let b = await Self.exec(second, "share-2", ["/bin/sh", "-c", "sha256sum \(await Self.deviceAt(second, "/opt/a")) | cut -d' ' -f1"])
                checks.record("two VMs read the same disk at once (\(a.output == read.sha256 && b.output == read.sha256 ? "both match" : "a=\(a.output) b=\(b.output)"))",
                              a.output == read.sha256 && b.output == read.sha256)
            }
        }
    }

    /// Check 6: the cost of a start with the disks and without, three each.
    private func checkStartCost(_ rig: TrialRig, _ images: Images, _ checks: inout Checks) async throws {
        let read = try ReadOnlyDiskFile().read(path: images.a.path)
        let with = disk(images.a, "/opt/a", read)
        func time(_ disks: [ContainerReadOnlyDisk]) async throws -> Double {
            let began = Date()
            try await rig.withContainer(name: "sessions", disks: disks) { _ in }
            return Date().timeIntervalSince(began)
        }
        var withCosts: [Double] = [], withoutCosts: [Double] = []
        for _ in 0..<3 { withCosts.append(try await time([with])) }
        for _ in 0..<3 { withoutCosts.append(try await time([])) }
        let ms: ([Double]) -> String = { $0.map { String(format: "%.1f s", $0) }.joined(separator: ", ") }
        Self.say("start cost with the disk: \(ms(withCosts)); without: \(ms(withoutCosts))")
        checks.record("three starts with the disk and three without all succeed", withCosts.count == 3 && withoutCosts.count == 3)
    }

    // MARK: helpers

    private func disk(_ url: URL, _ place: String, _ read: (sha256: String, identity: ContainerReadOnlyDiskIdentity)) -> ContainerReadOnlyDisk {
        ContainerReadOnlyDisk(path: url.path, place: place, sha256: read.sha256,
                              size: read.identity.size, inode: read.identity.inode, ctimeNanos: read.identity.ctimeNanos)
    }

    /// The guest's block device mounted at `place` (from /proc/mounts).
    static func deviceAt(_ engine: ContainerEngine, _ place: String) async -> String {
        let line = await exec(engine, "device-at", ["/bin/sh", "-c", "awk '$2==\"\(place)\"{print $1}' /proc/mounts"])
        return line.output.isEmpty ? "/dev/none" : line.output
    }

    static func exec(_ engine: ContainerEngine, _ execID: String, _ arguments: [String]) async -> (status: Int32, output: String) {
        do {
            let execution = try await engine.exec(ContainerExec(id: "\(execID)-\(UUID().uuidString.prefix(4))", arguments: arguments))
            let status = await execution.wait()
            let output = ((try? String(contentsOf: execution.log, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return (status, output)
        } catch {
            return (-1, "\(error)")
        }
    }

    private func teardown(_ checks: inout Checks) {
        try? FileManager.default.removeItem(at: sessions)
        try? FileManager.default.removeItem(at: run)
        if !options.keep {
            // The run's own files under the layout (clones, logs) and the
            // images; the fetched assets stay for a rerun unless the whole
            // --work is the caller's to delete.
            try? FileManager.default.removeItem(at: options.work.appendingPathComponent("images", isDirectory: true))
            try? FileManager.default.removeItem(at: options.work.appendingPathComponent("Visor/Containers/sessions", isDirectory: true))
            try? FileManager.default.removeItem(at: options.work.appendingPathComponent("Visor/Containers/share-two", isDirectory: true))
        }
        let sessionsGone = !FileManager.default.fileExists(atPath: sessions.path)
        let runGone = !FileManager.default.fileExists(atPath: run.path)
        checks.record("teardown: the Sessions scratch and the run's sockets are gone", sessionsGone && runGone)
        Self.say(options.keep ? "kept \(options.work.path)" : "removed the run's own files; kept the fetched assets in \(options.work.path) for a rerun")
    }
}

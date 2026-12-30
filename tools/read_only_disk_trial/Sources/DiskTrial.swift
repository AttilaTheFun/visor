// //tools/read_only_disk_trial: the Sessions container's read-only disks,
// tried for real on bare metal (a Mac with Apple silicon and macOS 26+, never
// a VM lease, which can't nest). It makes ext4 images in a throwaway --work
// folder, boots real throwaway containers with the real engine and the
// Containerization backend (so the drop/retry/check paths are the shipping
// ones), and reports a PASS or FAIL line for each check, then tears everything
// down. Nothing outside --work and /tmp/vrodt-* is written: the only
// read-write share is <work>/sessions.
//
// 1. Two read-only disks attached and mounted at their places; a large file on
//    each read back with the right SHA-256; in the guest a write and a remount
//    rw fail with the right error; afterwards the files' SHA-256 and ctime on
//    the Mac are unchanged.
// 2. The mounts are nosuid and nodev; a real setuid-root program on the disk
//    does not raise the effective user, while a control copy on a writable
//    filesystem does (else no-new-privileges is noted, and only the mount
//    option is proven).
// 3. An image that passes the cheap superblock check but still fails to mount
//    (a damaged group-descriptor table): the start fails with the disks, the
//    engine's log shows it start again without them, the running guest's
//    partitions and mounts match a start with no disks, and the status says
//    why. The images refused up front (not ext4, cut short, --dirty) are shown
//    refused with their reasons.
// 4. A file replaced between two starts is left off, then attached again after
//    its identity is taken afresh (Check Again); a sound disk beside it stays
//    attached on the first boot.
// 5. Two VMs with the same read-only disk at once, both reading it.
// 6. What a start costs with and without the disks (start alone, a warm-up
//    first, then alternating), three each.
// 7. Teardown: the run's own files are gone and nothing is left behind.
//
// With --quit the end of Visor is tried instead (QuitTrial), with --box a
// container's boxes (BoxTrial).
//
// The dirty-journal answer: an ext4 that wasn't unmounted cleanly is refused
// up front with its reason and never read or booted (we don't mount with
// noload, which would serve stale data); --dirty shows it. The --dirty image
// may have its needs-recovery flag set by hand (debugfs) rather than left by a
// real cut-off; that is enough here, since the check reads only the flag.

import DiskVolumes
import Foundation
import VisorContainer
import VisorContainerCore
import VisorProtocol

struct DiskTrial {
    let options: Options
    let id = String(UUID().uuidString.prefix(8)).lowercased()
    /// Short folder for the unix sockets and agent-proxy data.
    let run: URL

    init(options: Options) {
        self.options = options
        run = URL(fileURLWithPath: "/tmp/vrodt-\(id)", isDirectory: true)
    }

    static let saidLock = NSLock()
    static func say(_ line: String) {
        saidLock.lock(); defer { saidLock.unlock() }
        print("\(Date().formatted(.iso8601)) \(line)")
        fflush(stdout)
    }

    func start() async -> Int32 {
        let work = options.work.resolvingSymlinksInPath()
        let mode = options.quit ? "--quit" : options.box ? "--box" : "the read-only disks"
        Self.say("read-only-disk-trial: built from commit \(BuiltFrom.commit); three modes are in it: the read-only disks, --quit and --box; this run: \(mode)")
        Self.say("read-only-disk-trial: --work is \(work.path)")
        let (under, compared) = Self.forbidden(work)
        Self.say("--work is checked against: \(compared.joined(separator: ", "))")
        if let under {
            Self.say("FAIL: --work must be outside Visor's containers folder and every shared folder; \(work.path) is under \(under)")
            return 1
        }
        let host = ContainerHost.current
        Self.say("host: macOS \(host.systemVersion), Apple silicon \(host.isAppleSilicon), Virtualization \(host.virtualizationSupported)")
        guard host.canRunContainer else {
            Self.say("FAIL: this Mac can't run the container (Apple silicon, macOS 26 or later only)")
            return 1
        }

        // --work must be ours to delete at teardown: it may not exist, or be
        // empty, or already carry this tool's marker. Anything else (a mistyped
        // path onto a real folder) is refused before a thing is written or
        // removed.
        do {
            try claimWork(work)
        } catch {
            Self.say("FAIL: \(error)")
            return 1
        }

        var checks = Checks()
        let rig = TrialRig(options: options, work: work, run: run)
        do {
            try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try rig.startProxy()
            Self.say("shares into every container: \(rig.describeShares().joined(separator: "; "))")
            if options.quit {
                try await runQuitChecks(rig, &checks)
            } else if options.box {
                try await runBoxChecks(rig, &checks)
            } else {
                try await runChecks(rig, &checks)
            }
        } catch {
            checks.fail("the run", "\(error)")
        }
        rig.stopProxy()
        teardown(&checks)
        Self.say(checks.summary)
        return checks.failed.isEmpty ? 0 : 1
    }

    /// Visor's own containers folder, the Sessions volume, and the checkouts'
    /// folders (both the /Volumes/Sources and a Visor volume's /Volumes/Visor/Sources
    /// spellings): a --work under any of them is refused. Returns the one it's
    /// under (or nil) and the list it compared with (so a skipped locate is
    /// seen, not silent).
    static func forbidden(_ work: URL) -> (under: String?, compared: [String]) {
        let data = VisorFolders.locate().data
        var folders = ["/Volumes/Sources", "/Volumes/Visor/Sources", "/Applications/Visor.app", data.path]
        let volumes = DiskVolumes.locate(dataDirectory: data)
        folders.append(volumes.sessions.path)
        if let containers = try? ContainerLayout.locate(volumes).root.path {
            folders.append(containers)
        } else {
            folders.append("(could not locate the Visor containers folder; it was not added)")
        }
        let real = folders.filter { !$0.hasPrefix("(") }
        let under = real.first { ContainerReadOnlyDisk.isUnderSharedFolder(work.path, folders: [$0]) }
        return (under, folders)
    }

    /// The marker file this tool drops in --work so a later run (and teardown)
    /// knows the folder is its own and safe to write and delete inside.
    static let markerName = ".read-only-disk-trial"

    /// Refuses --work unless it is ours: it doesn't exist yet, or it's empty, or
    /// it already holds our marker. Creates it and drops the marker when it's
    /// cleared. Guards against a mistyped --work landing on a real folder whose
    /// contents teardown would then delete.
    private func claimWork(_ work: URL) throws {
        let fm = FileManager.default
        let marker = work.appendingPathComponent(Self.markerName)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: work.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw TrialError("--work \(work.path) is a file, not a folder") }
            if !fm.fileExists(atPath: marker.path) {
                // Hidden files count, and a folder that can't be listed isn't
                // taken for an empty one.
                guard try fm.contentsOfDirectory(atPath: work.path).isEmpty else {
                    throw TrialError("--work \(work.path) is not empty and has no \(Self.markerName) marker; "
                                     + "point --work at a new or this tool's own folder (it deletes files inside --work)")
                }
            }
        }
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: marker.path) {
            try Data("read-only-disk-trial work folder; safe to delete\n".utf8).write(to: marker)
        }
    }

    // MARK: images

    struct Images {
        let dir: URL
        let a: URL, b: URL, damaged: URL, notExt4: URL, cutShort: URL
        let aBigSha: String        // SHA-256 of /big on disk a
        let bPayloadSha: String    // SHA-256 of /payload on disk b
        let hasIDProgram: Bool     // whether /usr/bin/id was baked into a as setuid-root
    }

    private func makeImages(idProgram: Data?) throws -> Images {
        let dir = options.work.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = UInt64(options.sizeMiB) * 1024 * 1024
        let big = DiskImages.largeBytes(100 * 1024 * 1024)   // ~100 MiB, hashed in the guest
        let bPayload = Data("beta payload \(id)".utf8)
        var aEntries = [DiskImages.Entry("/payload", Data("alpha payload \(id)".utf8)),
                        DiskImages.Entry("/big", big)]
        if let idProgram { aEntries.append(DiskImages.Entry("/id", idProgram, mode: DiskImages.setuidProgram, uid: 0, gid: 0)) }
        let a = dir.appendingPathComponent("a.ext4")
        let b = dir.appendingPathComponent("b.ext4")
        try DiskImages.format(at: a, sizeBytes: size, aEntries)
        try DiskImages.format(at: b, sizeBytes: size, [DiskImages.Entry("/payload", bPayload)])
        let damaged = dir.appendingPathComponent("damaged.ext4")
        try DiskImages.damagedGroupDescriptors(at: damaged, sizeBytes: size)
        let notExt4 = dir.appendingPathComponent("not-ext4.ext4")
        try DiskImages.notExt4(at: notExt4, sizeBytes: size)
        let cutShort = dir.appendingPathComponent("cut-short.ext4")
        try DiskImages.cutShort(at: cutShort, sizeBytes: size)
        return Images(dir: dir, a: a, b: b, damaged: damaged, notExt4: notExt4, cutShort: cutShort,
                      aBigSha: Hashing.sha256(big), bPayloadSha: Hashing.sha256(bPayload), hasIDProgram: idProgram != nil)
    }

    // MARK: checks

    private func runChecks(_ rig: TrialRig, _ checks: inout Checks) async throws {
        // A first boot with no disks: take /usr/bin/id out through the share
        // (for the setuid check) and record the partitions and mounts a
        // no-disk container has (for check 3).
        var idProgram: Data?
        var baselinePartitions = "", baselineMounts = ""
        try await rig.withContainer(name: "prep", disks: []) { engine in
            _ = await Self.exec(engine, "extract-id", ["/bin/sh", "-c", "cp \"$(command -v id)\" \(TrialRig.sessionsInGuest)/id-bin"])
            idProgram = try? Data(contentsOf: rig.sessionsHost.appendingPathComponent("id-bin"))
            baselinePartitions = (await Self.exec(engine, "base-part", ["/bin/sh", "-c", "awk '{print $4}' /proc/partitions | sort"])).output
            baselineMounts = (await Self.exec(engine, "base-mnt", ["/bin/sh", "-c", "awk '{print $2}' /proc/mounts | sort"])).output
        }
        checks.record("a program was taken out of the container for the setuid check", idProgram != nil)

        let images = try makeImages(idProgram: idProgram)
        Self.say("images in \(images.dir.path); size \(options.sizeMiB) MiB each; /big SHA-256 \(images.aBigSha)")
        if let journaled = options.journaled {
            Self.say("--journaled \(journaled.path): SHA-256 \((try? ReadOnlyDiskFile().read(path: journaled.path).sha256) ?? "?")")
        }

        // The superblock check refuses the bad images up front, with reasons.
        let reader = ReadOnlyDiskFile()
        var refusals: [(URL, String, String)] = [
            (images.notExt4, "not an ext4 image", "not an ext4 disk image"),
            (images.cutShort, "cut short", "the disk image is cut short"),
        ]
        if let dirty = options.dirty {
            refusals.append((dirty, "not closed cleanly", "the disk image wasn't closed cleanly; make it again or unmount it properly"))
        }
        for (url, what, want) in refusals {
            let got = reader.ext4Problem(path: url.path) ?? "(accepted)"
            checks.record("a disk that is \(what) is refused with its reason (\(got))", got == want)
        }

        try await checkAttachReadImmutableAndSetuid(rig, images, &checks)
        try await checkDamagedReachesTheBootAndRetry(rig, images, baselinePartitions: baselinePartitions, baselineMounts: baselineMounts, &checks)
        try await checkReplacedThenCheckedAgain(rig, images, &checks)
        try await checkTwoVMsShareOneDisk(rig, images, &checks)
        try await checkJournaledAttaches(rig, &checks)
        try await checkStartCost(rig, images, &checks)
    }

    /// Checks 1 and 2.
    private func checkAttachReadImmutableAndSetuid(_ rig: TrialRig, _ images: Images, _ checks: inout Checks) async throws {
        let reader = ReadOnlyDiskFile()
        let beforeA = try reader.read(path: images.a.path), beforeB = try reader.read(path: images.b.path)
        let disks = [disk(images.a, "/opt/a", beforeA), disk(images.b, "/opt/b", beforeB)]
        try await rig.withContainer(name: "sessions", disks: disks) { engine in
            let attached = Set((await engine.status()).readOnlyDisks.filter(\.attached).map(\.place))
            checks.record("both disks attached at their places (\(attached.sorted()))", attached == ["/opt/a", "/opt/b"])

            // Read a file on each back by SHA-256.
            let bigHash = await Self.exec(engine, "sha-a-big", ["/bin/sh", "-c", "sha256sum /opt/a/big | cut -d' ' -f1"])
            checks.record("/opt/a/big reads back with the right SHA-256", bigHash.ran && bigHash.output == images.aBigSha)
            let bHash = await Self.exec(engine, "sha-b", ["/bin/sh", "-c", "sha256sum /opt/b/payload | cut -d' ' -f1"])
            checks.record("/opt/b/payload reads back with the right SHA-256", bHash.ran && bHash.output == images.bPayloadSha)

            // A write and a remount read-write fail — with the right error.
            let write = await Self.exec(engine, "write", ["/bin/sh", "-c", "echo x > /opt/a/intruder"])
            checks.record("a write to the mount fails with a read-only error (\(write.output))",
                          write.ran && write.status != 0 && write.output.contains("Read-only file system"))
            let remount = await Self.exec(engine, "remount", ["/bin/sh", "-c", "mount -o remount,rw /opt/a 2>&1"])
            checks.record("a remount read-write is refused (\(remount.output))", remount.ran && remount.status != 0)

            // The block device: its node may not exist (fewer devices since
            // 0.113.1). When it does, a write to it must fail; when it doesn't,
            // record that (the Mac-unchanged check below is the real proof).
            let device = await Self.deviceAt(engine, "/opt/a")
            let isBlock = await Self.exec(engine, "is-block", ["/bin/sh", "-c", "[ -b \(device) ] && echo block || echo none"])
            if isBlock.output == "block" {
                let toDevice = await Self.exec(engine, "write-device", ["/bin/sh", "-c", "dd if=/dev/zero of=\(device) bs=512 count=1 2>&1"])
                checks.record("a write to the block device \(device) fails (\(toDevice.output))", toDevice.ran && toDevice.status != 0)
            } else {
                checks.record("no read-only block-device node in the guest (\(device)); the unchanged-on-the-Mac check is the proof", true)
            }

            // Check 2: nosuid and nodev, and a real setuid program neutralised.
            let mounts = await Self.exec(engine, "mounts", ["/bin/sh", "-c", "grep ' /opt/a ' /proc/mounts"])
            checks.record("the mount is nosuid and nodev (\(mounts.output))", mounts.output.contains("nosuid") && mounts.output.contains("nodev"))
            if images.hasIDProgram { await Self.setuidCheck(engine, &checks) }
        }
        let afterA = try reader.read(path: images.a.path), afterB = try reader.read(path: images.b.path)
        checks.record("the images' SHA-256 and ctime are unchanged on the Mac",
                      afterA.sha256 == beforeA.sha256 && afterA.identity == beforeA.identity
                      && afterB.sha256 == beforeB.sha256 && afterB.identity == beforeB.identity)
    }

    /// A real setuid-root program on the read-only (nosuid) disk, and a control
    /// copy on the writable root filesystem, each run as an ordinary user.
    ///
    /// The control sits at `/opt/control/id` in a world-reachable (0755) folder
    /// so uid 65534 can actually reach and exec it — in /root (0700) it couldn't,
    /// and the "Permission denied" that followed looked like the setuid bit being
    /// honoured. The control proves the test can work here: only when it gains
    /// root (prints `0`) does the disk's not gaining root mean the nosuid mount.
    private static func setuidCheck(_ engine: ContainerEngine, _ checks: inout Checks) async {
        let script = """
            mkdir -p /opt/control && chmod 755 /opt/control
            cp /opt/a/id /opt/control/id 2>/dev/null && chown 0:0 /opt/control/id && chmod 4755 /opt/control/id || echo "control-setup-failed"
            if command -v setpriv >/dev/null 2>&1; then
              echo "disk=$(setpriv --reuid 65534 --regid 65534 --clear-groups /opt/a/id -u 2>&1)"
              echo "control=$(setpriv --reuid 65534 --regid 65534 --clear-groups /opt/control/id -u 2>&1)"
            else
              echo "no-setpriv"
            fi
            """
        let out = await exec(engine, "setuid", ["/bin/sh", "-c", script])
        let lines = Dictionary(uniqueKeysWithValues: out.output.split(separator: "\n").compactMap { line -> (String, String)? in
            let parts = line.split(separator: "=", maxSplits: 1); return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        })
        if out.output.contains("no-setpriv") {
            checks.record("the setuid file is on a nosuid mount; couldn't drop privileges here (no setpriv), so only the mount option is proven", true)
            return
        }
        let disk = lines["disk"] ?? "?", control = lines["control"] ?? "?"
        if control == "0" {
            // The control reached root: setuid works here, so the disk's staying
            // 65534 is the nosuid mount doing its job.
            checks.record("a setuid-root program gains root on a writable filesystem (control \(control)) but not on the read-only disk (\(disk))",
                          disk == "65534")
        } else if control == "65534" {
            // The control stayed nobody too: no-new-privileges in this guest, so
            // the disk's result proves nothing beyond the mount option itself.
            checks.record("the mount is nosuid; the control also stayed nobody (no-new-privileges here), so only the mount option is proven", true)
        } else {
            // Any other control result (an error, a setup failure) — the test
            // couldn't be run, so it's a FAIL, not a quiet pass.
            checks.record("the setuid control didn't run as expected (control=\(control), disk=\(disk)); can't judge the nosuid mount", false)
        }
    }

    /// Check 3.
    private func checkDamagedReachesTheBootAndRetry(_ rig: TrialRig, _ images: Images, baselinePartitions: String,
                                                    baselineMounts: String, _ checks: inout Checks) async throws {
        let reader = ReadOnlyDiskFile()
        checks.record("the damaged image passes the cheap superblock check (so it must reach the boot)",
                      reader.ext4Problem(path: images.damaged.path) == nil)
        let sound = disk(images.a, "/opt/a", try reader.read(path: images.a.path))
        let damaged = disk(images.damaged, "/opt/bad", try reader.read(path: images.damaged.path))
        try await rig.withContainer(name: "sessions", disks: [sound, damaged]) { engine in
            let status = await engine.status()
            checks.record("the container runs after the failed boot (started again without the disks)", status.state == .running)
            let offs = status.readOnlyDisks.filter { !$0.attached }
            checks.record("both disks are off, with reasons (\(status.readOnlyDisks.map { "\($0.place):\($0.off ?? "on")" }))",
                          offs.count == 2 && offs.allSatisfy { $0.off != nil })
            // The partitions and mounts match a start with no disks.
            let partitions = (await Self.exec(engine, "part", ["/bin/sh", "-c", "awk '{print $4}' /proc/partitions | sort"])).output
            let mounts = (await Self.exec(engine, "mnt", ["/bin/sh", "-c", "awk '{print $2}' /proc/mounts | sort"])).output
            checks.record("the running guest's partitions match a start with no disks", partitions == baselinePartitions)
            // Two questions, each its own check. Not "nothing under /opt":
            // every container has Visor's own programs at /opt/visor/bin.
            let places = Set(mounts.split(separator: "\n").map(String.init))
            let onDisks = ["/opt/a", "/opt/bad"].filter(places.contains)
            checks.record("neither read-only disk is mounted in the running guest (\(onDisks.isEmpty ? "none" : onDisks.joined(separator: ", ")))",
                          !mounts.isEmpty && onDisks.isEmpty)
            let differences = Self.differences(baselineMounts, mounts)
            checks.record("the running guest's mounts match a start with no disks (\(differences.isEmpty ? "no difference" : differences))",
                          !mounts.isEmpty && differences.isEmpty)
        }
        // The first VM was gone before the second started: the engine logs the
        // start-again line, which it writes only once the failed VM is gone.
        let logged = rig.logLines().contains { $0.contains("starting again without them") || $0.contains("without the read-only disks") }
        checks.record("the engine's log shows it started again without the disks (so the first VM was gone first)", logged)
    }

    /// Check 4.
    private func checkReplacedThenCheckedAgain(_ rig: TrialRig, _ images: Images, _ checks: inout Checks) async throws {
        let reader = ReadOnlyDiskFile()
        let good = disk(images.a, "/opt/a", try reader.read(path: images.a.path))
        var changing = disk(images.b, "/opt/b", try reader.read(path: images.b.path))
        try await rig.withContainer(name: "sessions", disks: [good, changing]) { engine in
            let attached = Set((await engine.status()).readOnlyDisks.filter(\.attached).map(\.place))
            checks.record("both attached before the change", attached == ["/opt/a", "/opt/b"])
        }
        // Replace b's file while "Visor is stopped": different bytes, so a
        // different identity.
        try DiskImages.format(at: images.b, sizeBytes: UInt64(options.sizeMiB) * 1024 * 1024,
                              [DiskImages.Entry("/payload", Data("beta replaced \(id)".utf8))])
        try await rig.withContainer(name: "sessions", disks: [good, changing]) { engine in
            let status = await engine.status()
            let a = status.readOnlyDisks.first { $0.place == "/opt/a" }
            let b = status.readOnlyDisks.first { $0.place == "/opt/b" }
            checks.record("the sound disk beside it is still attached on the first boot (no retry)", a?.attached == true)
            checks.record("the replaced disk is left off with its reason (\(b?.off ?? "on"))", b?.attached == false && b?.off != nil)
        }
        // Check Again: take b's identity afresh, then it attaches once more.
        changing = disk(images.b, "/opt/b", try reader.read(path: images.b.path))
        try await rig.withContainer(name: "sessions", disks: [good, changing]) { engine in
            let b = (await engine.status()).readOnlyDisks.first { $0.place == "/opt/b" }
            checks.record("after Check Again the disk attaches again", b?.attached == true)
        }
    }

    /// Check 5: a second rig (its own relay) so each container keeps its own
    /// sessions-lease token; both share --work's assets and the one disk file.
    private func checkTwoVMsShareOneDisk(_ rig: TrialRig, _ images: Images, _ checks: inout Checks) async throws {
        let read = try ReadOnlyDiskFile().read(path: images.a.path)
        let one = disk(images.a, "/opt/a", read)
        let run2 = URL(fileURLWithPath: "/tmp/vrodt-\(id)-2", isDirectory: true)
        try FileManager.default.createDirectory(at: run2, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: run2) }
        let rig2 = TrialRig(options: options, work: options.work.resolvingSymlinksInPath(), run: run2)
        try rig2.startProxy()
        defer { rig2.stopProxy() }
        try await rig.withContainer(name: "sessions", disks: [one]) { first in
            try await rig2.withContainer(name: "share-two", disks: [one]) { second in
                let a = await Self.exec(first, "share-1", ["/bin/sh", "-c", "sha256sum /opt/a/big | cut -d' ' -f1"])
                let b = await Self.exec(second, "share-2", ["/bin/sh", "-c", "sha256sum /opt/a/big | cut -d' ' -f1"])
                checks.record("two VMs read the same disk at once (\(a.output == images.aBigSha && b.output == images.aBigSha ? "both match" : "a=\(a.output) b=\(b.output)"))",
                              a.ran && b.ran && a.output == images.aBigSha && b.output == images.aBigSha)
            }
        }
    }

    /// --journaled: attach the real-mke2fs journalled image, verify its files in
    /// the guest against the SHA256SUMS it carries (and, when a block node is
    /// present, hash the whole device too), and the Mac's file unchanged.
    private func checkJournaledAttaches(_ rig: TrialRig, _ checks: inout Checks) async throws {
        guard let journaled = options.journaled else { return }
        let reader = ReadOnlyDiskFile()
        let before = try reader.read(path: journaled.path)
        try await rig.withContainer(name: "sessions", disks: [disk(journaled, "/opt/j", before)]) { engine in
            let attached = (await engine.status()).readOnlyDisks.first { $0.place == "/opt/j" }?.attached == true
            checks.record("the journalled image attaches", attached)
            let mounts = await Self.exec(engine, "j-mounts", ["/bin/sh", "-c", "grep ' /opt/j ' /proc/mounts"])
            checks.record("the journalled mount is read-only, nosuid, nodev (\(mounts.output))",
                          mounts.output.contains("ro,") && mounts.output.contains("nosuid") && mounts.output.contains("nodev"))
            // The real proof the data reads back: the image carries a SHA256SUMS
            // (made on Linux) over a few files, one of them large. Verify it in
            // the guest in both cases — a passing `sha256sum -c` means every file
            // read back byte-for-byte.
            let verify = await Self.exec(engine, "j-verify", ["/bin/sh", "-c", "cd /opt/j && sha256sum -c SHA256SUMS 2>&1"])
            checks.record("the journalled image's files verify against its SHA256SUMS (\(verify.output.split(separator: "\n").last.map(String.init) ?? ""))",
                          verify.ran && verify.status == 0)
            // When a block-device node is present, also hash the whole device
            // against the Mac's file — a stronger check than reading the files.
            let device = await Self.deviceAt(engine, "/opt/j")
            let isBlock = await Self.exec(engine, "j-is-block", ["/bin/sh", "-c", "[ -b \(device) ] && echo block || echo none"])
            if isBlock.output == "block" {
                let hash = await Self.exec(engine, "j-sha", ["/bin/sh", "-c", "sha256sum \(device) | cut -d' ' -f1"])
                checks.record("the journalled device reads back as the file on the Mac", hash.ran && hash.output == before.sha256)
            } else {
                checks.record("no block-device node for the journalled disk; SHA256SUMS in the guest is the read-back proof", true)
            }
        }
        let after = try reader.read(path: journaled.path)
        checks.record("the journalled image's SHA-256 and ctime are unchanged on the Mac",
                      after.sha256 == before.sha256 && after.identity == before.identity)
    }

    /// Check 6: the cost of a start alone (not the stop), a warm-up first, then
    /// alternating with and without the disk so neither profits from the
    /// other's warm caches.
    private func checkStartCost(_ rig: TrialRig, _ images: Images, _ checks: inout Checks) async throws {
        let with = disk(images.a, "/opt/a", try ReadOnlyDiskFile().read(path: images.a.path))
        _ = try await rig.timedStart(name: "sessions", disks: [])   // warm-up, unmeasured
        var withCosts: [Double] = [], withoutCosts: [Double] = []
        for _ in 0..<3 {
            withCosts.append(try await rig.timedStart(name: "sessions", disks: [with]))
            withoutCosts.append(try await rig.timedStart(name: "sessions", disks: []))
        }
        let show: ([Double]) -> String = { $0.map { String(format: "%.1f s", $0) }.joined(separator: ", ") }
        Self.say("start cost (start alone) with the disk: \(show(withCosts)); without: \(show(withoutCosts))")
        checks.record("three starts with the disk and three without all reached running", withCosts.count == 3 && withoutCosts.count == 3)
    }

    // MARK: helpers

    /// The lines only one of two lists has: `-` only `before`, which come first, and `+` only `after`.
    static func differences(_ before: String, _ after: String) -> String {
        let changes = after.split(separator: "\n").difference(from: before.split(separator: "\n"))
        let gone = changes.removals.map { change in if case .remove(_, let line, _) = change { "-\(line)" } else { "" } }
        let more = changes.insertions.map { change in if case .insert(_, let line, _) = change { "+\(line)" } else { "" } }
        return (gone + more).joined(separator: " ")
    }

    private func disk(_ url: URL, _ place: String, _ read: (sha256: String, identity: ContainerReadOnlyDiskIdentity)) -> ContainerReadOnlyDisk {
        ContainerReadOnlyDisk(path: url.path, place: place, sha256: read.sha256,
                              size: read.identity.size, inode: read.identity.inode, ctimeNanos: read.identity.ctimeNanos)
    }

    static func deviceAt(_ engine: ContainerEngine, _ place: String) async -> String {
        let line = await exec(engine, "device-at", ["/bin/sh", "-c", "awk '$2==\"\(place)\"{print $1}' /proc/mounts"])
        return line.output.isEmpty ? "/dev/none" : line.output
    }

    /// A process run in the guest: its exit status, what it wrote (stdout and
    /// stderr, in the log), and whether it ran at all (false when the exec
    /// itself couldn't start — so a check never passes on a -1 that never ran).
    /// Its name is its own: a log that is there already is written on in.
    static func exec(_ engine: ContainerEngine, _ execID: String, _ arguments: [String]) async -> (status: Int32, output: String, ran: Bool) {
        do {
            let execution = try await engine.exec(ContainerExec(id: "\(execID)-\(UUID().uuidString)", arguments: arguments))
            let status = await execution.wait()
            let output = ((try? String(contentsOf: execution.log, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return (status, output, true)
        } catch {
            return (-1, "\(error)", false)
        }
    }

    private func teardown(_ checks: inout Checks) {
        try? FileManager.default.removeItem(at: run)
        if !options.keep {
            try? FileManager.default.removeItem(at: options.work.appendingPathComponent("images", isDirectory: true))
            try? FileManager.default.removeItem(at: options.work.appendingPathComponent("sessions", isDirectory: true))
            try? FileManager.default.removeItem(at: options.work.appendingPathComponent("Visor/Containers/sessions", isDirectory: true))
            try? FileManager.default.removeItem(at: options.work.appendingPathComponent("Visor/Containers/prep", isDirectory: true))
            try? FileManager.default.removeItem(at: options.work.appendingPathComponent("Visor/Containers/share-two", isDirectory: true))
            try? FileManager.default.removeItem(at: options.work.appendingPathComponent("Visor/Containers/quit", isDirectory: true))
            try? FileManager.default.removeItem(at: options.work.appendingPathComponent("Visor/Containers/box", isDirectory: true))
            try? FileManager.default.removeItem(at: options.work.appendingPathComponent("Visor/Containers/box-control", isDirectory: true))
        }
        let runGone = !FileManager.default.fileExists(atPath: run.path)
        checks.record("teardown: the run's sockets and data are gone", runGone)
        Self.say(options.keep ? "kept \(options.work.path)" : "removed the run's own files; kept the fetched assets in \(options.work.path) for a rerun")
    }
}

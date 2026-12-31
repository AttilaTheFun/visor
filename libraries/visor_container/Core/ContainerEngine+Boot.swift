// Starting the Sessions container: the assets had (fetched once, checked
// each time), Visor's Linux programs staged under the link rule (the
// relay-client link check, before the boot), the root filesystem cloned
// from the template when there's none of this image, agent-proxy's
// authorities staged (ContainerEngine+Trust), agent-proxy's MCP
// pass-through's servers put in its Claude's own file (ContainerClaudeMCP,
// before anything in it runs) and its Claude's CLAUDE.md made where there's
// none (ContainerClaudeInstructions), the relay and the driver link listening, the
// boot, the authorities trusted, and then `relay-client check` run in it
// (the egress check).

import Foundation
import VisorProtocol

extension ContainerEngine {
    /// Running (or with no egress) once this returns; one start at a time,
    /// a second caller waiting for the first's.
    func ensureStarted() async throws {
        // Two VMs never have its disk mounted at once.
        while let stopping { await stopping.value }
        if machine != nil, state == .running || state == .noEgress { return }
        if let starting { return try await starting.value }
        guard !leaving else { throw ContainerEngineError.leaving }
        // Started again (an exec, Start, a server's start): no longer held.
        held = nil
        let task = Task { try await self.boot() }
        starting = task
        defer { starting = nil }
        try await task.value
    }

    private func boot() async throws {
        let configuration = context.configuration()
        guard configuration.enabled else { throw ContainerEngineError.off }
        try await checkLetGo()
        guard context.host.canRunContainer else {
            throw ContainerEngineError.cannotRun("it needs macOS 26 or later on Apple silicon, where Virtualization can make a VM "
                                                 + "(this is macOS \(context.host.systemVersion)).")
        }
        set(.starting)
        do {
            try await bootChecked(configuration)
        } catch {
            // A failed check has said "no egress" already; anything else
            // leaves it stopped.
            if state == .starting { set(.stopped) }
            throw error
        }
    }

    private func assets(_ configuration: ContainerEngineConfiguration, _ layout: ContainerLayout) -> ContainerAssets {
        ContainerAssets(layout: layout, image: configuration.image, repository: configuration.imageRepository, diskGiB: configuration.diskGiB,
                        pins: context.pins, access: context.imageAccess, backend: context.assets, log: context.log)
    }

    /// All its next start boots from fetched and checked, beside the one
    /// that runs.
    func prepareNextStart() async throws {
        let configuration = context.configuration()
        guard let image = configuration.image else { throw ContainerAssetsError.noImagePinned }
        _ = try await fetched(configuration, context.locate(), image)
    }

    /// The assets, with room for a second disk looked for before and after
    /// an image is fetched, where there'll be one.
    private func fetched(_ configuration: ContainerEngineConfiguration, _ layout: ContainerLayout, _ image: ImageDigest) async throws -> PreparedAssets {
        try checkRoom(configuration, layout, image)
        let assets = try await prepared(assets(configuration, layout))
        try checkRoom(configuration, layout, image)
        return assets
    }

    /// The assets, saying so in the status and the log where they aren't
    /// here yet: that takes minutes, and there's no limit to it.
    private func prepared(_ assets: ContainerAssets) async throws -> PreparedAssets {
        guard !assets.status().isComplete else { return try await assets.prepare() }
        preparing = "Preparing its image for a new disk: this can take several minutes."
        context.log("container: preparing its image (fetched or unpacked first): this can take several minutes")
        defer { preparing = nil }
        let prepared = try await assets.prepare()
        context.log("container: its image is ready")
        return prepared
    }

    /// Room for a new disk while the one there is is set aside: none of the
    /// disk's own is taken until it's written to, so it's what to work in,
    /// and the image's download and its unpacked copy where they aren't here.
    private func checkRoom(_ configuration: ContainerEngineConfiguration, _ layout: ContainerLayout, _ image: ImageDigest) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: layout.rootfs.path), let record = RootfsRecord.read(layout.rootfsRecord),
              record.hadBoxes == true ? record.image != image.value || record.gib != configuration.diskGiB
                  : record.image != image.value && (configuration.imageChosen || record.chosen == true),
              !files.fileExists(atPath: layout.keptDisk(image: image, gib: configuration.diskGiB).file.path),
              let free = context.freeBytes(layout.root) else { return }
        let here = files.fileExists(atPath: layout.template(image: image, gib: UInt64(configuration.diskGiB)).path)
        let needed = here ? Self.workingRoomGiB : Self.workingRoomGiB + Self.imageRoomGiB
        guard free >= needed << 30 else { throw ContainerEngineError.noRoom(neededGiB: needed, freeBytes: free) }
    }

    private func bootChecked(_ configuration: ContainerEngineConfiguration, withoutReadOnlyDisks: Bool = false) async throws {
        let layout = try context.locate()
        self.layout = layout
        guard let image = configuration.image else { throw ContainerAssetsError.noImagePinned }
        let assets = try await fetched(configuration, layout, image)

        // The relay-client link check, before the boot: a relay-client that
        // doesn't resolve inside the mount would leave it with no way out.
        let tools: URL
        do {
            guard let programs = context.linuxPrograms else { throw ContainerAssetsError.toolMissing("relay-client (this build has no Linux programs)") }
            tools = try ToolsFolder.stage(from: programs, layout: layout, version: context.version)
        } catch {
            throw noEgress("the relay-client link check failed: \(Self.describe(error))")
        }
        guard let port = configuration.relayPort else { throw noEgress(ContainerEngineError.noRelayPort.description) }

        let rootfs = try prepareRootfs(layout, template: assets.template, image: image, chosen: configuration.imageChosen)
        writeOutFailed = nil
        disk = nil
        lookAtDisk(mounted: false)
        let trusted = stageAuthorities(layout)
        configuration.claudeMCP?.write(log: context.log)
        configuration.claudeInstructions?.write(log: context.log)
        SessionsIgnore.write(in: context.sessionsOnHost, log: context.log)
        let agents = try await shareAgentPackages(layout, configuration)
        var managed: [ContainerBootSpec.Share] = []
        if let claude = configuration.managedClaude {
            let folder = layout.ownFolder.appendingPathComponent("claude-code", isDirectory: true)
            try claude.write(into: folder, log: context.log)
            managed = [ContainerBootSpec.Share(source: folder.path, destination: ContainerManagedClaude.inGuest, readOnly: true)]
        }
        try FileManager.default.createDirectory(at: layout.logs, withIntermediateDirectories: true)
        let relay = HostRelay(socketPath: context.relaySocket.path, port: port, lease: context.name, token: context.relayToken, log: context.log)
        try relay.start()
        let driverLink = Self.driverLink(context)
        do {
            try driverLink.start()
        } catch {
            relay.stop()
            throw error
        }
        var spec = ContainerBootSpec(
            name: context.name, kernel: assets.kernel, initfs: assets.initfs, rootfs: rootfs, image: image.reference(in: configuration.imageRepository), store: layout.store,
            cpus: configuration.cpus, memoryBytes: UInt64(configuration.memoryGiB) << 30,
            shares: shares(tools, configuration) + agents + managed + (trusted ? [ContainerBootSpec.Share(source: layout.trust.path, destination: Self.trustInGuest,
                                                                                       readOnly: true)] : []),
            sockets: [ContainerBootSpec.Socket(host: context.relaySocket.path, guest: HostRelay.guestPath),
                      ContainerBootSpec.Socket(host: context.driverSocket.path, guest: Self.driverInGuest)],
            arguments: Self.mainArguments, mainLog: layout.log(process: "relay-client"), bootLog: layout.bootLog)
        // Without it, never asked for here: installing it is a person's, in Settings.
        if configuration.rosetta {
            let missing = context.rosetta().missing
            spec.rosetta = missing == nil
            if let missing { note(missing) }
        }
        // Read-only disks a person added: each verified cheaply (file there,
        // same size, inode and change time), attached read-only. The retry
        // after a boot that failed with them leaves them all off.
        let (readOnlyDisks, readOnlyStatus) = resolveReadOnlyDisks(configuration, without: withoutReadOnlyDisks)
        spec.disks = readOnlyDisks
        for off in readOnlyStatus where off.off != nil { note("read-only disk at \(off.place) left off: \(off.off!)") }
        context.log("container: booting \(image.reference(in: configuration.imageRepository)) (\(configuration.cpus) CPUs, \(configuration.memoryGiB) GiB, \(spec.rosetta ? "Rosetta, " : "")no network), "
                    + "relayed to agent-proxy on port \(port), Visor's driver at \(Self.driverURL) in it")
        let machine: any ContainerMachine
        do {
            guard !leaving else { throw ContainerEngineError.leaving }
            machine = try await context.backend.boot(spec)
        } catch {
            relay.stop()
            driverLink.stop()
            guard let failure = error as? ContainerBootFailure else { throw error }
            // Said by checkGone, where its VM stays; else why it failed is all.
            // Not for long where Visor is about to end: leave() waits for this.
            try? await Self.within((leaving ? EndLimits.onTerm(grace: context.termGrace()) : .stopping).stop) { [log = context.log] in
                try await Self.stopOrCutOff(failure.machine, log: log)
            }
            let gone = await checkGone(failure.machine)
            if gone { expectDiskOfFailedBoot(layout) }
            // A disk that fails to mount is one step of the start, so it
            // stops the whole start. Start once more without the read-only
            // disks, and say which weren't attached — but only once this VM
            // has let go of the root filesystem: a VM that stays holds the
            // disk, and a second on it is the one thing never allowed. When
            // it stays, checkGone has kept it in mind, so the next start fails
            // its checkLetGo until it's gone.
            if gone, !spec.disks.isEmpty, !withoutReadOnlyDisks, !leaving {
                note("the container didn't start with its read-only disks (\(Self.describe(failure.cause))); starting again without them")
                return try await bootChecked(configuration, withoutReadOnlyDisks: true)
            }
            throw failure.cause
        }
        generation += 1
        let booting = generation
        self.machine = machine
        self.relay = relay
        self.driverLink = driverLink
        booted = (configuration.cpus, configuration.memoryGiB, configuration.diskGiB, spec.rosetta, image)
        readOnlyDiskStatus = readOnlyStatus
        sharesAgents = !agents.isEmpty
        idleSince = context.now()
        Task { [weak self] in
            let status = await machine.waitMain()
            await self?.mainEnded(status, generation: booting)
        }
        if trusted { await trustAuthorities(machine, layout) }
        if trusted || configuration.bazelrc != nil { await setUpBazel(machine, layout, lines: configuration.bazelrc) }
        try await checkEgressAgain()
        await allowForBoxes(machine, configuration)
        deleteOwedBoxes(layout)
        lookAtDevices(machine, layout)
    }

    /// The main process: relay-client, the relay its way out and the
    /// driver's port forwarded on its loopback, running a process that waits.
    static var mainArguments: [String] {
        [relayClient, "run", "--relay", HostRelay.guestPath, "--forward", "\(driverPortInGuest)=\(driverInGuest)", "--"] + waits
    }

    /// The driver link: the guest's connections on /run/visor/driver.sock
    /// to Visor's driver on loopback, with no header (the agents' JWTs
    /// authenticate them; nothing of agent-proxy's is in the way).
    static func driverLink(_ context: Context) -> UnixBridge {
        UnixBridge(name: "driver link", target: "Visor's driver", socketPath: context.driverSocket.path, port: context.driverPort,
                   opening: { .plain }, log: context.log)
    }

    /// The folders shared in: Sessions read-write (its host folder at its
    /// guest path), the programs read-only at /opt/visor/bin, and the
    /// checkouts' folder where there is one outside Sessions.
    func shares(_ tools: URL, _ configuration: ContainerEngineConfiguration) -> [ContainerBootSpec.Share] {
        let folders = sharedFolderPairs(configuration)
        return [ContainerBootSpec.Share(source: folders[0].host, destination: folders[0].guest, readOnly: false),
                ContainerBootSpec.Share(source: tools.path, destination: Self.toolsInGuest, readOnly: true)]
            + folders.dropFirst().map { ContainerBootSpec.Share(source: $0.host, destination: $0.guest, readOnly: false) }
    }

    /// Sessions, then the checkouts' folder when it's set outside Sessions
    /// (in the guest): each with its host folder.
    public nonisolated func sharedFolderPairs(_ configuration: ContainerEngineConfiguration) -> [SharedFolder] {
        let sessions = context.sessionsShare
        guard let checkouts = configuration.checkoutsShare, !Self.isInside(checkouts.guest, sessions.guest) else { return [sessions] }
        return [sessions, checkouts]
    }

    /// sessions/rootfs.ext4: kept while it's of this image, else a new
    /// clone of the template (APFS clones it: only what's written takes
    /// room), made beside it and moved into place once whole. Where a person
    /// chose either image, the disk that was there is set aside whole, and
    /// one set aside earlier for this image and size comes back.
    func prepareRootfs(_ layout: ContainerLayout, template: URL, image: ImageDigest, chosen: Bool) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: layout.ownFolder, withIntermediateDirectories: true)
        let kept = files.fileExists(atPath: layout.rootfs.path) ? RootfsRecord.read(layout.rootfsRecord) : nil
        let gib = ContainerLayout.gib(ofTemplate: template.lastPathComponent)
        // A New Disk is wanted only when its marker names the disk there now
        // (by the id in its record): once that disk is replaced, the fresh
        // one has another id, so a marker left behind can't replace it again.
        let markerID = (try? String(contentsOf: layout.newDiskMarker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let newDisk = markerID != nil && markerID == (kept?.id ?? "")
        if markerID != nil, !newDisk { try? files.removeItem(at: layout.newDiskMarker) }
        if !newDisk, let kept, kept.image == image.value, kept.gib == gib { return layout.rootfs }
        var record = RootfsRecord(image: image.value, template: template.lastPathComponent, chosen: chosen)
        record.id = UUID().uuidString
        let earlier = layout.keptDisk(image: image, gib: gib)
        if !newDisk, files.fileExists(atPath: earlier.file.path) {
            try leaveRootfs(layout, kept, for: image, chosen: chosen, newDisk: false, gib: gib)
            // The record first: a disk without one would be made again.
            var back = record
            let before = RootfsRecord.read(ContainerLayout.record(ofKept: earlier.file))
            back.hadBoxes = before?.hadBoxes
            back.boxesToDelete = before?.boxesToDelete
            try back.write(layout.rootfsRecord)
            try files.moveItem(at: earlier.file, to: layout.rootfs)
            try? files.removeItem(at: ContainerLayout.record(ofKept: earlier.file))
            context.log("container: its disk of image \(image.short) (\(gib) GiB) is back")
            return layout.rootfs
        }
        context.log("container: a new root filesystem, cloned from \(template.lastPathComponent)\(newDisk ? " (a New Disk)" : "")")
        let partial = layout.ownFolder.appendingPathComponent(".rootfs.partial-\(UUID().uuidString).ext4")
        defer { try? files.removeItem(at: partial) }
        try files.copyItem(at: template, to: partial)
        try leaveRootfs(layout, kept, for: image, chosen: chosen, newDisk: newDisk, gib: gib)
        try files.moveItem(at: partial, to: layout.rootfs)
        try record.write(layout.rootfsRecord)
        // The fresh disk's id now differs from the marker's, so leaving it is
        // only tidying up: a failure here can't replace this disk again.
        if newDisk { try? files.removeItem(at: layout.newDiskMarker) }
        return layout.rootfs
    }

    /// The disk there is, out of the way of another. Set aside to recover
    /// from, under a name it never comes back by itself under, when it may
    /// be damaged or a New Disk replaces it; set aside whole, to come back on
    /// its image and size, when a box was ever made on it or it's of another
    /// image a person chose; else deleted. `fallbackGiB` names a disk whose
    /// record is missing (the current size will do). Never writes over or
    /// moves onto another set-aside disk.
    private func leaveRootfs(_ layout: ContainerLayout, _ record: RootfsRecord?, for next: ImageDigest, chosen: Bool, newDisk: Bool, gib fallbackGiB: Int) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: layout.rootfs.path) else {
            try? files.removeItem(at: layout.rootfsRecord)
            return
        }
        let header = DiskHeader.read(layout.rootfs)
        // No readable ext4 header on a real-sized disk (a real one is GiBs)
        // is the worst damage there is, so set it aside rather than delete
        // it; a tiny file isn't a disk (a test's stand-in), so leave it be.
        let bytes = (try? files.attributesOfItem(atPath: layout.rootfs.path)[.size] as? Int) ?? 0
        let suspect = header.map { $0.errors > 0 || (!$0.clean && !$0.hasJournal) } ?? (bytes >= Self.smallestRealDiskBytes)
        let image = record.flatMap { ImageDigest($0.image) } ?? next
        let gib = record?.gib ?? fallbackGiB

        func setAside(recovery: Bool) throws {
            try files.createDirectory(at: layout.keptFolder, withIntermediateDirectories: true)
            // A whole backup takes the exact `<hex>-<gib>` name it comes back
            // under, but only when it's free: onto another disk it would throw
            // and over its record it would ruin it, so it becomes a recovery
            // copy (a unique name, no coming back by itself) then.
            let canonical = layout.keptDisk(image: image, gib: gib)
            let disk = recovery || files.fileExists(atPath: canonical.file.path)
                ? layout.keptRecoveryDisk(image: image, gib: gib) : canonical
            var aside = record ?? RootfsRecord(image: image.value, template: "rootfs-\(gib).ext4", chosen: chosen)
            if disk.recovery { aside.suspect = true }
            if aside.id == nil { aside.id = UUID().uuidString }
            try aside.write(ContainerLayout.record(ofKept: disk.file))
            try files.moveItem(at: layout.rootfs, to: disk.file)
            context.log("container: its disk of image \(image.short) (\(gib) GiB) is set aside \(disk.recovery ? "to recover from" : "whole")")
        }

        if newDisk || suspect {
            try setAside(recovery: true)
        } else if let record, let recImage = ImageDigest(record.image), record.hadBoxes == true || (recImage != next && (chosen || record.chosen == true)) {
            try setAside(recovery: false)
        } else {
            try? files.removeItem(at: layout.rootfs)
        }
        try? files.removeItem(at: layout.rootfsRecord)
    }

    /// `relay-client check` in it, a few tries: running if it passes, no
    /// egress (and the error) if it doesn't.
    func checkEgressAgain() async throws {
        guard let machine, let layout else { throw ContainerEngineError.notRunning }
        let booting = generation
        var said = ""
        for attempt in 1...3 {
            let log = layout.log(process: "relay-check")
            let spec = ContainerProcessSpec(id: "relay-check-\(booting)-\(attempt)", arguments: [Self.relayClient, "check"], log: log)
            let before = (try? FileManager.default.attributesOfItem(atPath: log.path)[.size] as? Int) ?? 0
            let status: Int32?
            do {
                status = try await Self.run(machine.exec(spec), within: context.checkTimeout)
            } catch {
                status = nil
                said = Self.describe(error)
            }
            guard generation == booting, self.machine != nil else { throw ContainerEngineError.notRunning }
            let output = Self.tail(log, from: before)
            if status == 0 {
                egress = "relay-client check passed" + (output.isEmpty ? "" : ": \(output)")
                set(.running)
                context.log("container: running, \(egress ?? "")")
                return
            }
            said = status.map { "relay-client check ended \($0)" + (output.isEmpty ? "" : ": \(output)") }
                ?? (said.isEmpty ? "relay-client check didn't end within \(context.checkTimeout)" : said)
            if attempt < 3 { try? await Task.sleep(for: context.checkRetryPause) }
        }
        throw noEgress(said)
    }

    /// No egress: the state, what the check said, and the error to throw.
    func noEgress(_ why: String) -> ContainerEngineError {
        egress = why
        set(.noEgress)
        return .noEgress(why)
    }

    /// The main process (relay-client) ended: the container is gone with it.
    func mainEnded(_ status: Int32, generation ended: Int) async {
        guard ended == generation, machine != nil else { return }
        note("its main process (relay-client) ended with \(status): the container stopped")
        await stop(reason: "its main process ended")
    }

    /// A process's status, or nil if it didn't end within `limit` (it's
    /// killed then).
    static func run(_ process: any ContainerMachineProcess, within limit: Duration) async -> Int32? {
        await withTaskGroup(of: Int32?.self) { group in
            group.addTask { (try? await process.wait()) ?? -1 }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            if first == nil { try? await process.signal(9) }
            group.cancelAll()
            return first == -1 ? nil : first
        }
    }

    /// The last line written to `log` after `offset`.
    static func tail(_ log: URL, from offset: Int) -> String {
        guard let data = try? Data(contentsOf: log), data.count > offset else { return "" }
        let text = String(decoding: data[offset...], as: UTF8.self)
        return text.split(whereSeparator: \.isNewline).last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }

    static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "\(error)"
    }
}

// Settings' Sessions container section (docs/containers.md): its switch,
// its CPUs, memory and disk (the default, or a number within this Mac's, as the
// server's `containerLimits` say: taken at its next start, which the
// section says), the readiness row under them — this Mac (macOS 26 or later, Apple silicon,
// virtualization), the Visor volume, and the assets on it — and the
// container as the server's engine has it (`GET /api/container`: its state,
// CPUs and memory, image, egress check and errors), with Start and Stop;
// and whether its Claude is signed in (its own sign-in, from `/login` in a
// session there: docs/containers.md, "Claude's sign-in").
// The admin container has a section of its own: its own switch, CPUs,
// memory, Claude sign-in and status (`/api/container/admin`). Either may be on, or both.
// The switch is off, and can't be turned on, unless this Mac can run it.
// The readiness is read here, as files and this Mac's own facts: nothing is
// fetched (the container engine does that when it first starts).

import DiskVolumes
import Foundation
import SwiftUI
import VisorClient
import VisorContainer
import VisorContainerCore
import VisorProtocol
import VisorServer
import VisorUI

/// The email the admin container's agents commit with, sent once it's
/// entered.
private struct AdminCommitEmailRow: View {
    var email: String
    var set: (String) -> Void
    @State private var typed = ""

    var body: some View {
        VStack(alignment: .leading) {
            TextField("Commit email", text: $typed, prompt: Text("GitHub's noreply address"))
                .onSubmit { if typed != email { set(typed) } }
                .accessibilityIdentifier("admin-container-git-email")
            Text("Commits made there are yours. Enter the address your own commits use, if a project checks it. Press Return to "
                 + "save; agents take it at their next start.")
                .font(.caption).foregroundColor(.secondary)
        }
        .task(id: email) { typed = email }
    }
}

@MainActor
struct ContainerSettingsSection: View {
    var settings: ServerControls.Settings
    /// The admin container's section, rather than the Sessions container's.
    var admin = false
    /// What the CPUs and memory may be set to on this Mac; nil from a
    /// server that doesn't say, which shows no pickers.
    var limits: ServerControls.ContainerLimits?
    var client: VisorAgentServer
    var send: (ServerControlsChange) -> Void
    @State private var readiness: ContainerReadiness?
    @State private var image: ImageDigest?
    @State private var status: ContainerStatus?
    @State private var problem: String?
    @State private var busy = false
    /// The disk size picked, until the person says yes to an empty disk.
    @State private var newDisk: Int?
    @State private var askingDisk = false
    @State private var askingNewDisk = false
    @State private var keptDisks: [KeptDisk] = []

    var body: some View {
        Section {
            if !admin { VolumeRoomRow() }
            let readiness = readiness ?? Self.look(chosenImage, digest: chosenDigest, diskGiB: diskGiB).readiness
            Toggle(admin ? "Run approved sessions in an admin container" : "Run sessions in a container",
                   isOn: Binding(get: { readiness.isEnabled(setting: enabled) },
                                 set: { send(admin ? .adminContainer(enabled: $0) : ServerControlsChange(containerEnabled: $0)) }))
                .disabled(!readiness.canEnable)
                .accessibilityIdentifier(admin ? "admin-container-enabled" : "container-enabled")
            if admin {
                Text("A VM of its own, beside the Sessions container or alone. Only sessions you move there run in it; "
                     + "their GitHub and Nimbus calls act as you.")
                    .font(.caption).foregroundColor(.secondary)
            }
            resourcesRows
            if let limits {
                ContainerSessionMemoryRow(gib: admin ? settings.adminContainerSessionMemoryGiB : settings.containerSessionMemoryGiB, limits: limits,
                                          memoryGiB: status?.memoryGiB ?? memoryGiB ?? limits.defaultMemoryCapGiB, admin: admin, send: send)
            }
            ContainerRosettaRow(isOn: admin ? settings.adminContainerRosetta : settings.containerRosetta, running: status?.rosetta, admin: admin, send: send)
            if !admin { ContainerBoxesRow(boxes: settings.containerBoxes, send: send) }
            if admin { AdminCommitEmailRow(email: settings.adminContainerGitEmail) { send(.adminContainer(gitEmail: $0)) } }
            if admin { AdminGitHubTokenRow() }
            ForEach(readiness.checks) { check in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: check.ok ? "checkmark.circle.fill" : "xmark.circle")
                        .foregroundColor(check.ok ? .green : .secondary)
                    VStack(alignment: .leading) {
                        Text(check.name)
                        Text(check.detail).font(.caption).foregroundColor(.secondary)
                    }
                }
            }
            claudeRow
            if !admin { ContainerCodexSignInRow(status: status) }
            if !admin { ContainerProgramsRow(status: status, client: client) }
            if !admin { OpenRouterKeyRow() }
            if !admin { AntigravityRow(status: status, act: { action in act { try await client.antigravity(action) } }, busy: busy) }
            Text(imageLine)
                .font(.caption).foregroundColor(.secondary)
                .textSelection(.enabled)
            ContainerImageRow(image: chosenImage, other: admin ? settings.containerImage : settings.adminContainerImage, admin: admin, send: send)
            ForEach(keptDisks) { disk in
                KeptDiskRow(disk: disk, admin: admin) { keptDisks = KeptDiskRow.disks(admin: admin) }
            }
            if !admin { OldTemplatesRow(settings: settings) }
            if !admin {
                ContainerReadOnlyDisksRow(disks: settings.containerReadOnlyDisks, status: status?.readOnlyDisks ?? [],
                                          work: status?.readOnlyDiskWork, client: client, reload: { send(ServerControlsChange()) })
            }
            statusRow
        } header: {
            Text(admin ? "Admin Container" : "Sessions Container")
        }
        .task(id: "\(chosenImage.address) \(chosenDigest) \(diskGiB ?? 0)") {
            let look = Self.look(chosenImage, digest: chosenDigest, diskGiB: diskGiB)
            readiness = look.readiness
            image = look.image
        }
        .task(id: enabled) {
            // While Settings is open, as the server's engine has it.
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(status?.state == .starting || (status?.idleRestart.map { $0.phase != .gaveUp } ?? false) || status?.antigravity?.installing == true || status?.readOnlyDiskWork?.phase == .reading ? 2 : 10))
            }
        }
    }

    /// Its CPUs and memory: the default, or a number within this Mac's,
    /// each sent as it's picked; and when they're taken.
    @ViewBuilder private var resourcesRows: some View {
        if let limits {
            Picker("CPUs", selection: Binding(get: { cpus }, set: { cpus in
                let amount = cpus.map(ServerControlsChange.Amount.to) ?? .byDefault
                send(admin ? .adminContainer(cpus: amount) : ServerControlsChange(containerCPUs: amount))
            })) {
                Text("Default (\(limits.defaultCPUs))").tag(Int?.none)
                ForEach(Self.choices(limits.minimumCPUs, limits.maximumCPUs, set: cpus), id: \.self) { cpus in
                    Text("\(cpus)").tag(Int?.some(cpus))
                }
            }
            .accessibilityIdentifier(admin ? "admin-container-cpus" : "container-cpus")
            Picker("Memory", selection: Binding(get: { memoryGiB }, set: { gib in
                let amount = gib.map(ServerControlsChange.Amount.to) ?? .byDefault
                send(admin ? .adminContainer(memoryGiB: amount) : ServerControlsChange(containerMemoryGiB: amount))
            })) {
                Text("Default (half of what's free at its start, \(limits.minimumMemoryGiB)–\(limits.defaultMemoryCapGiB) GiB)")
                    .tag(Int?.none)
                ForEach(Self.choices(limits.minimumMemoryGiB, limits.maximumMemoryGiB, set: memoryGiB),
                        id: \.self) { gib in
                    Text("\(gib) GiB").tag(Int?.some(gib))
                }
            }
            .accessibilityIdentifier(admin ? "admin-container-memory" : "container-memory")
            Text(resourcesNote).font(.caption).foregroundColor(.secondary)
            Picker("Disk", selection: Binding(get: { diskGiB ?? limits.defaultDiskGiB }, set: { gib in
                guard gib != diskGiB ?? limits.defaultDiskGiB else { return }
                // Back to the disk it runs on: that one is kept, so nothing to ask.
                if gib == runningDiskGiB { return setDisk(gib, limits) }
                newDisk = gib
                askingDisk = true
            })) {
                ForEach(Self.diskChoices(limits, set: diskGiB), id: \.self) { gib in
                    Text(gib == limits.defaultDiskGiB ? "Default (\(gib) GiB)" : "\(gib) GiB").tag(gib)
                }
            }
            .accessibilityIdentifier(admin ? "admin-container-disk" : "container-disk")
            // (The size stays in `newDisk` as the dialog closes: its title and its button's action still have it.)
            .confirmationDialog("Start on an empty \(newDisk ?? limits.defaultDiskGiB) GiB disk?", isPresented: $askingDisk,
                                presenting: newDisk) { gib in
                Button("Use an Empty Disk", role: .destructive) { setDisk(gib, limits) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("At its next start the container gets a new disk, and what's on its disk now is gone: what agents installed there, "
                     + "and builds' output. " + diskSetAsideClause + " "
                     + "Sessions, sign-ins and checkouts are on this Mac's volumes, and stay.")
            }
            Text(diskNote(limits)).font(.caption).foregroundColor(.secondary)
            newDiskRow
        }
    }

    /// New Disk: a fresh, empty disk at the container's next start, the disk
    /// there set aside to recover from. Its own, apart from a size change,
    /// for when the disk now is damaged or to be started over at the same
    /// size and image.
    @ViewBuilder private var newDiskRow: some View {
        let wanted = status?.newDiskWanted == true
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading) {
                Text(wanted ? "A New Disk starts at its next start" : "Start over on a new disk")
                Text(wanted
                     ? "The disk there now is set aside to recover from, below, and the container starts on a fresh, empty one. Stop and Start, or Restart, to do it now."
                     : "Replaces the disk the container runs on with a fresh, empty one at its next start, at the same size and image. The disk there is set aside to recover from, below — not deleted. Sessions, sign-ins and checkouts stay.")
                    .font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Button(wanted ? "Cancel New Disk" : "New Disk…") {
                if wanted { newDiskAct(wanted: false) } else { askingNewDisk = true }
            }
            .disabled(busy)
            .accessibilityIdentifier(admin ? "admin-container-new-disk" : "container-new-disk")
        }
        .confirmationDialog("Start over on a new, empty disk?", isPresented: $askingNewDisk) {
            Button("Start Over on a New Disk", role: .destructive) { newDiskAct(wanted: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("At its next start the container gets a fresh, empty disk: what agents installed there and builds' output won't be on it. "
                 + "The disk there now is set aside, whole, to recover from (below) — not deleted — and doesn't come back by itself. "
                 + "Sessions, sign-ins and checkouts are on this Mac's volumes, and stay.")
        }
    }

    private func newDiskAct(wanted: Bool) { act { try await client.newDiskContainer(wanted: wanted, admin: admin) } }

    /// This section's container's switch, CPUs and memory as set.
    private var enabled: Bool { admin ? settings.adminContainerEnabled : settings.containerEnabled }
    private var cpus: Int? { admin ? settings.adminContainerCPUs : settings.containerCPUs }
    private var diskGiB: Int? { admin ? settings.adminContainerDiskGiB : settings.containerDiskGiB }
    private var chosenImage: ContainerImageSetting { admin ? settings.adminContainerImage : settings.containerImage }
    private var chosenDigest: String { admin ? settings.adminContainerImageDigest : settings.containerImageDigest }
    private var memoryGiB: Int? { admin ? settings.adminContainerMemoryGiB : settings.containerMemoryGiB }

    /// What a picker offers: `least` to `most` (none where `most` is less),
    /// and what's set if the settings file holds another.
    static func choices(_ least: Int, _ most: Int, set: Int?) -> [Int] {
        var choices = most >= least ? Array(least...most) : []
        if let set, !choices.contains(set) { choices = (choices + [set]).sorted() }
        return choices
    }

    /// The disk's sizes offered: each twice the one before.
    static func diskChoices(_ limits: ServerControls.ContainerLimits, set: Int?) -> [Int] {
        var choices = [64, 128, 256, 512, 1024, 2048].filter { $0 >= limits.minimumDiskGiB && $0 <= limits.maximumDiskGiB }
        for other in [limits.defaultDiskGiB, set ?? limits.defaultDiskGiB] where !choices.contains(other) { choices.append(other) }
        return choices.sorted()
    }

    private func setDisk(_ gib: Int, _ limits: ServerControls.ContainerLimits) {
        send(.disk(gib == limits.defaultDiskGiB ? .byDefault : .to(gib), admin: admin))
    }

    /// The size of the disk the container runs on now; nil while it doesn't run.
    private var runningDiskGiB: Int? { status?.state == .running || status?.state == .noEgress ? status?.diskGiB : nil }

    private var hasBoxes: Bool { !admin && settings.containerBoxes != nil }

    /// Whether the disk the container runs on now is set aside when it's
    /// replaced, rather than deleted: so where it's damaged or ever had a box.
    private var keptOnReplace: Bool { status?.disk?.keptOnReplace == true }
    /// Whether that disk may be damaged (so, set aside to recover from).
    private var diskSuspect: Bool { status?.disk?.isSuspect == true }
    /// Whether that disk is set aside whole and comes back on its image and
    /// size (a box was made on it), rather than to recover from.
    private var diskReturns: Bool { keptOnReplace && !diskSuspect }

    /// What a size change does with the disk there now, named precisely
    /// where it's known.
    private var diskSetAsideClause: String {
        if diskSuspect { return "The disk there now may be damaged, so it's set aside to recover from, below — not deleted." }
        if diskReturns { return "The disk there now had a box, so it's set aside whole, below, and comes back when you return to this size." }
        return status?.disk == nil && hasBoxes
            ? "It isn't set aside, unless an agent ever made a box on it, when it is."
            : "It isn't set aside: going back to this size starts an empty disk."
    }

    /// What a new size does, and what the running container has until then.
    private func diskNote(_ limits: ServerControls.ContainerLimits) -> String {
        let note = "A new size starts an empty disk at the container's next start: what agents installed in it and builds' output are gone"
            + " (a damaged disk" + (hasBoxes ? ", or one that ever had a box," : "") + " is set aside, below). "
            + "Sessions, sign-ins and checkouts stay. The disk takes this Mac's space only as it fills."
        guard let has = runningDiskGiB, has != diskGiB ?? limits.defaultDiskGiB else { return note }
        return note + " It runs on its \(has) GiB disk until then."
    }

    /// When new CPUs and memory are taken, and what the running container
    /// has until then.
    private var resourcesNote: String {
        let note = "CPUs and memory apply at the container's next start: after its idle stop, or Stop and Start. "
            + "Visor doesn't restart it for them."
        guard let status, status.state == .running || status.state == .noEgress, let cpus = status.cpus,
              let memory = status.memoryGiB else { return note }
        let changed = (self.cpus ?? cpus) != cpus || (memoryGiB ?? memory) != memory
        return changed ? note + " It runs with \(cpus) CPUs and \(memory) GiB until then." : note
    }

    /// Whether the container's Claude is signed in (its own sign-in, from
    /// `/login` in a session there).
    @ViewBuilder private var claudeRow: some View {
        if let status {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: status.claudeSignedIn == true ? "checkmark.circle.fill" : "xmark.circle")
                    .foregroundColor(status.claudeSignedIn == true ? .green : .secondary)
                VStack(alignment: .leading) {
                    Text("Claude sign-in: " + ContainerClaudeWords.state(status.claudeSignedIn))
                        .accessibilityIdentifier(admin ? "admin-container-claude-state" : "container-claude-state")
                    Text(ContainerClaudeWords.footer(status.claudeSignedIn, admin: admin))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }

    /// The container as the engine has it, with Start and Stop.
    @ViewBuilder private var statusRow: some View {
        if let status {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: Self.symbol(status.state)).foregroundColor(status.state == .running ? .green : .secondary)
                VStack(alignment: .leading) {
                    Text(status.state.label)
                    Text(Self.detail(status)).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                    if let preparing = status.preparing { Text(preparing).font(.caption).foregroundColor(.secondary) }
                    if let errors = status.disk?.errorsSaid({ Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .shortened) }) {
                        Text(errors).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                            .accessibilityIdentifier(admin ? "admin-container-disk-errors" : "container-disk-errors")
                    }
                    if let disk = status.disk, let warning = disk.warning {
                        Text(warning + " Files on it may be wrong. Copy what matters to a shared folder (Sessions, say)."
                             + (disk.keptOnReplace
                                ? " New Disk, or another size or image, starts a fresh, empty disk at its next start and sets this one aside to recover from — it isn't deleted."
                                : " New Disk starts a fresh, empty disk at its next start and sets this one aside to recover from. Another size or image may delete it."))
                            .font(.caption).foregroundColor(.red).textSelection(.enabled)
                    }
                    if let egress = status.egress { Text(egress).font(.caption).foregroundColor(.secondary).textSelection(.enabled) }
                    ForEach(Array(status.errors.enumerated()), id: \.offset) { _, error in
                        Text(error).font(.caption).foregroundColor(.red).textSelection(.enabled)
                    }
                }
                Spacer()
                if status.state == .running, status.idleRestart?.phase == .restarting {
                    ProgressView().controlSize(.small)
                } else if status.state == .running {
                    if status.idleRestart?.phase != .waiting {
                        Button("Restart When Idle") { act { try await client.restartContainerWhenIdle(admin: admin) } }.disabled(busy)
                            .help("Its sessions finish what they do and start nothing new; it restarts once none works. After an hour it gives up.")
                            .accessibilityIdentifier(admin ? "admin-container-restart-idle" : "container-restart-idle")
                    }
                    Button("Restart") { act { try await client.restartContainer(admin: admin) } }.disabled(busy)
                        .help("Downloads and checks a new image first, if one is set, and restarts only then. What agents are doing in it is interrupted.")
                }
                if status.state == .running || status.state == .noEgress || status.state == .starting {
                    Button("Stop") { act { try await client.stopContainer(admin: admin) } }.disabled(busy || status.state == .starting)
                }
                if status.state == .stopped || status.state == .noEgress {
                    Button(status.state == .noEgress ? "Check Again" : "Start") { act { try await client.startContainer(admin: admin) } }.disabled(busy)
                }
            }
        }
        ContainerIdleRestartRow(status: status, admin: admin, busy: busy, now: { act { try await client.restartContainer(admin: admin) } },
                                cancel: { act { try await client.cancelContainerRestart(admin: admin) } },
                                again: { act { try await client.restartContainerWhenIdle(admin: admin) } })
        if let problem { Text(problem).font(.caption).foregroundColor(.red) }
    }

    private func refresh() async {
        keptDisks = KeptDiskRow.disks(admin: admin)
        do {
            status = try await client.containerStatus(admin: admin)
            problem = nil
        } catch {
            problem = VisorAgentServer.problem(error)
        }
    }

    private func act(_ call: @escaping () async throws -> ContainerStatus) {
        busy = true
        Task {
            do {
                status = try await call()
                problem = nil
            } catch {
                problem = VisorAgentServer.problem(error)
            }
            busy = false
        }
    }

    static func symbol(_ state: ContainerState) -> String {
        switch state {
        case .running: "shippingbox.fill"
        case .starting: "hourglass"
        case .noEgress: "exclamationmark.triangle"
        case .stopped, .off: "shippingbox"
        }
    }

    /// Its resources, image and processes, a line.
    static func detail(_ status: ContainerStatus) -> String {
        var parts: [String] = []
        if let cpus = status.cpus, let memory = status.memoryGiB { parts.append("\(cpus) CPUs, \(memory) GiB") }
        if let disk = status.diskGiB { parts.append("\(disk) GiB disk") }
        if status.rosetta == true { parts.append("Rosetta") }
        if let image = status.image.flatMap({ ImageDigest($0) }) { parts.append("image \(image.short)") }
        if status.state == .running { parts.append("\(status.processes) process\(status.processes == 1 ? "" : "es")") }
        if let port = status.relayPort { parts.append("relay port \(port)") }
        if let minutes = status.idleMinutes { parts.append("stops after \(minutes) idle minutes") }
        return parts.joined(separator: " · ")
    }

    private var imageLine: String {
        if !chosenImage.address.isEmpty { return "Image \(chosenImage.address), from Settings." }
        guard let image else { return "No agent image pinned: this build has no container.json, and the settings name no image digest." }
        let from = chosenDigest.isEmpty ? "this release's" : "the settings' (imageDigest)"
        return "Image \(image.reference()), \(from)."
    }

    /// This Mac's readiness, and the image it would run.
    static func look(_ chosen: ContainerImageSetting, digest override: String, diskGiB: Int?) -> (readiness: ContainerReadiness, image: ImageDigest?) {
        let volumes = DiskVolumes.locate(dataDirectory: MacPlaces.folders.data)
        let image = ContainerImageAddress(chosen.address).flatMap { ImageDigest($0.digest) }
            ?? ContainerAssets.image(manifest: ContainerManifest.inResources(Bundle.main.resourceURL), override: override.isEmpty ? nil : override)
        let assets = (try? ContainerLayout.locate(volumes)).map {
            ContainerAssets(layout: $0, image: image, diskGiB: diskGiB ?? ContainerSettings.defaultDiskGiB, backend: ContainerizationBackend()).status()
        }
        return (ContainerReadiness(host: .current, volume: volumes.visor, assets: assets), image)
    }
}

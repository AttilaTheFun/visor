// The Sessions container's CPUs, memory cap and idle minutes as `PUT
// /api/settings` changes them (docs/containers.md, Settings): each within
// this computer's, or the change refused with why (never clamped), `null`
// or `"default"` back to its default, kept in ServerSettings.container.
// The CPUs, memory and disk are taken at the container's next start: a running
// VM isn't resized, and the server never restarts it for them, so its
// sessions go on. The idle minutes are taken at once (the idle stop reads
// them each time it looks), and so is the most memory each session may use:
// its wrapper is told (DriverMessage.memory_limit).

import VisorProtocol

extension VisorServer {
    /// When a change takes effect, as `containerLimits.note` says it.
    static let containerResourcesNote = "CPUs and memory are taken at the container's next start: after its idle stop, a Stop and Start, "
        + "or Visor's restart. A running container isn't restarted for them. A new disk size is taken then too, and starts an empty disk. "
        + "Idle minutes are taken at once."

    /// What the container's CPUs, memory and idle minutes may be set to on
    /// this computer, and their defaults.
    var containerLimits: ServerControls.ContainerLimits {
        let host = hostResources()
        var limits = ServerControls.ContainerLimits(
            minimumCPUs: ContainerSettings.minimumCPUs, maximumCPUs: ContainerSettings.maximumCPUs(cores: host.cores),
            defaultCPUs: ContainerSettings.defaultCPUs(cores: host.cores), minimumMemoryGiB: ContainerSettings.minimumMemoryGiB,
            maximumMemoryGiB: max(ContainerSettings.maximumMemoryGiB(physicalBytes: host.memoryBytes), 0),
            defaultMemoryCapGiB: ContainerSettings.defaultMemoryCapGiB, minimumIdleMinutes: ContainerSettings.idleMinutesRange.lowerBound,
            maximumIdleMinutes: ContainerSettings.idleMinutesRange.upperBound, defaultIdleMinutes: ContainerSettings.defaultIdleMinutes,
            note: Self.containerResourcesNote)
        limits.minimumDiskGiB = ContainerSettings.diskGiBRange.lowerBound
        limits.maximumDiskGiB = ContainerSettings.diskGiBRange.upperBound
        limits.defaultDiskGiB = ContainerSettings.defaultDiskGiB
        limits.maximumSessionMemoryGiB = ContainerSettings.sessionMemoryGiBRange.upperBound
        limits.defaultSessionMemoryGiB = ContainerSettings.defaultSessionMemoryGiB
        return limits
    }

    /// `change`'s CPUs, memory and idle minutes set in `container`;
    /// why not when one can't be, and `container` left as it was.
    func applyContainerResources(_ change: ServerControlsChange, to container: inout ContainerSettings) -> String? {
        applyContainerResources(cpus: change.containerCPUs, memoryGiB: change.containerMemoryGiB, diskGiB: change.containerDiskGiB,
                                idleMinutes: change.containerIdleMinutes, sessionMemoryGiB: change.containerSessionMemoryGiB,
                                keys: "container", named: "the Sessions container", to: &container)
    }

    /// The admin container's, as the Sessions container's.
    func applyAdminContainerResources(_ change: ServerControlsChange, to container: inout ContainerSettings) -> String? {
        applyContainerResources(cpus: change.adminContainerCPUs, memoryGiB: change.adminContainerMemoryGiB, diskGiB: change.adminContainerDiskGiB,
                                idleMinutes: change.adminContainerIdleMinutes,
                                sessionMemoryGiB: change.adminContainerSessionMemoryGiB, keys: "adminContainer", named: "the admin container",
                                to: &container)
    }

    /// The amounts given set in `container` (`keys` prefixes their names in
    /// a refusal, `named` says which container in the log).
    private func applyContainerResources(cpus: ServerControlsChange.Amount?, memoryGiB: ServerControlsChange.Amount?, diskGiB: ServerControlsChange.Amount?,
                                         idleMinutes: ServerControlsChange.Amount?, sessionMemoryGiB: ServerControlsChange.Amount?, keys: String, named: String,
                                         to container: inout ContainerSettings) -> String? {
        let host = hostResources()
        var next = container
        switch cpus {
        case nil: break
        case .byDefault: next.cpus = nil
        case .to(let cpus):
            if let problem = ContainerSettings.refusal(cpus: cpus, cores: host.cores, named: named.capitalizedFirst) { return problem }
            next.cpus = cpus
        case .unreadable(let value): return "\(keys)CPUs is a whole number, or null for the default, not \(value.encoded())."
        }
        switch memoryGiB {
        case nil: break
        case .byDefault: next.memoryGiB = nil
        case .to(let gib):
            if let problem = ContainerSettings.refusal(memoryGiB: gib, physicalBytes: host.memoryBytes, named: named.capitalizedFirst) { return problem }
            next.memoryGiB = gib
        case .unreadable(let value): return "\(keys)MemoryGiB is a whole number of GiB, or null for the default, not \(value.encoded())."
        }
        switch diskGiB {
        case nil: break
        case .byDefault: next.diskGiB = nil
        case .to(let gib):
            if let problem = ContainerSettings.refusal(diskGiB: gib, named: named.capitalizedFirst) { return problem }
            next.diskGiB = gib
        case .unreadable(let value): return "\(keys)DiskGiB is a whole number of GiB, or null for the default, not \(value.encoded())."
        }
        switch idleMinutes {
        case nil: break
        case .byDefault: next.idleMinutes = ContainerSettings.defaultIdleMinutes
        case .to(let minutes):
            if let problem = ContainerSettings.refusal(idleMinutes: minutes, named: named.capitalizedFirst) { return problem }
            next.idleMinutes = minutes
        case .unreadable(let value): return "\(keys)IdleMinutes is a whole number, or null for the default, not \(value.encoded())."
        }
        switch sessionMemoryGiB {
        case nil: break
        case .byDefault: next.sessionMemoryGiB = nil
        case .to(let gib):
            if let problem = ContainerSettings.refusal(sessionMemoryGiB: gib, named: named.capitalizedFirst) { return problem }
            next.sessionMemoryGiB = gib
        case .unreadable(let value):
            return "\(keys)SessionMemoryGiB is a whole number of GiB, 0 for no limit, or null for the default, not \(value.encoded())."
        }
        if next.cpus != container.cpus || next.memoryGiB != container.memoryGiB {
            let cpus = next.cpus.map { "\($0)" } ?? "the default"
            let memory = next.memoryGiB.map { "\($0) GiB" } ?? "the default"
            Self.log("\(named)'s CPUs are \(cpus), its memory \(memory): taken at its next start")
        }
        if next.resolvedDiskGiB != container.resolvedDiskGiB {
            Self.log("\(named)'s disk is \(next.resolvedDiskGiB) GiB: a new, empty one at its next start")
        }
        if next.sessionMemoryBytes != container.sessionMemoryBytes {
            let bytes = next.sessionMemoryBytes
            Self.log("\(named)'s sessions may each use \(bytes == 0 ? "any amount of memory" : "\(bytes >> 30) GiB of memory")")
        }
        container = next
        return nil
    }

    /// The most memory each session in `container` may use, in bytes; 0 for
    /// no limit.
    func sessionMemoryBytes(in container: PlacedContainer) -> UInt64 {
        ((container == .admin ? settings.adminContainer : settings.container) ?? ContainerSettings()).sessionMemoryBytes
    }

    /// The limit told to the wrapper of every session in `container`: at
    /// once, with no restart.
    func holdSessionsToTheirMemory(in container: PlacedContainer) {
        let bytes = sessionMemoryBytes(in: container)
        for record in sessions where self.container(of: record) == container {
            (record.process as? HandingBackProcess)?.setMemoryLimit(bytes)
        }
    }
}

private extension String {
    /// Its first letter a capital, to start a sentence.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

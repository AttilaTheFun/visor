// The Sessions container's settings (docs/containers.md): whether it's on,
// its CPUs and memory, how long it stays up with no session in it, and an
// image digest in place of the release's. Kept in the server's settings
// (`ServerSettings.container`); none there is these defaults, and off.
// The container itself is the Mac's (libraries/visor_container): these are
// only what's kept.

import Foundation
import VisorProtocol

public struct ContainerSettings: Codable, Equatable, Sendable {
    /// Whether sessions may be placed in the container. Off by default; it
    /// takes effect only on a Mac that can run it (macOS 26 or later, Apple
    /// silicon, virtualization), whatever this says.
    public var enabled = false
    /// Its CPUs; nil for the default (ContainerSettings.defaultCPUs).
    public var cpus: Int?
    /// Its memory in GiB; nil for the default, sized when it starts from
    /// what's free then (ContainerSettings.defaultMemoryGiB).
    public var memoryGiB: Int?
    /// Its disk's size in GiB; nil for the default. It's what's in the
    /// container but not on a shared folder: what agents installed, and
    /// builds' output. Another size starts it on a new, empty disk, so only
    /// a person changes it; the default never moves with a release, or
    /// every disk kept would go with it.
    public var diskGiB: Int?
    /// Whether programs made for Intel run in it, under Apple's Rosetta: each
    /// container's own, off unless a person turns it on.
    public var rosetta = false
    /// The boxes its agents may make (docs/containers.md, "Boxes"); nil,
    /// unless a person turns them on: none. The Sessions container's alone.
    public var boxes: ContainerBoxes?
    /// The most memory each session in it may use, in GiB, with everything
    /// its agent runs and its files in /dev/shm; nil for the default, 0 for
    /// no limit.
    public var sessionMemoryGiB: Int?
    /// Minutes with no session in it before it's stopped (its memory given
    /// back: what the guest frees isn't, while it runs).
    public var idleMinutes = ContainerSettings.defaultIdleMinutes
    /// An image digest (`sha256:…`) in place of the one the release pins
    /// in container.json, of the same repository
    /// (ghcr.io/attilathefun/visor-agent): never a tag. Nil for the
    /// release's.
    public var imageDigest: String?
    /// Another image than the release's, from any registry: at the next
    /// start, on a new, empty disk. Each container's own: one that names
    /// none has the release's. Its registry's key is with the server's secrets
    /// (`imageKeyName`), never here. Nil for the release's.
    public var image: ContainerImageSetting?
    /// A folder of this Mac's for the sessions' checkouts, mounted
    /// read-write at the same path in the container (an absolute path);
    /// nil: none, the checkouts are on Sessions. Where they belong is still
    /// open (docs/containers.md: Sessions is case-insensitive on both Macs,
    /// and the proposal is a case-sensitive `/Volumes/Work`), so it's a
    /// setting rather than a decision.
    public var checkouts: String?
    /// The email the admin container's agents commit with, as the owner:
    /// the address their own commits use (a contributor agreement's check
    /// goes by it). Nil for the GitHub account's noreply address. Never
    /// logged. The Sessions container's agents commit as the gate's bot,
    /// whatever its own says.
    public var gitEmail: String?
    /// Lines for Bazel in the container (a bazelrc's: a remote cache, say),
    /// read before a repository's own; nil: none. Every agent in it reads
    /// them: never a secret.
    public var bazelrc: String?
    /// The agents' programs a person chose a version of, by the program's
    /// name (`claude`, `codex`); none: the image's.
    public var agentPrograms: [String: AgentProgramChoice] = [:]
    /// Read-only disks a person added (ContainerReadOnlyDisk): disk image
    /// files on this Mac, each attached read-only at a whole path in the
    /// container. Empty unless a person adds one. At most
    /// `ContainerReadOnlyDisk.maximum`, one place each.
    public var disks: [ContainerReadOnlyDisk] = []

    public init() {}

    /// The most the default gives it, whatever's free; a setting may give
    /// more (24 GiB of the Mini's 32, which runs agents and Visor alone).
    public static let defaultMemoryCapGiB = 24
    /// The least it's given, and the least a setting may give it.
    public static let minimumMemoryGiB = 4
    /// The least CPUs a setting may give it.
    public static let minimumCPUs = 1
    /// The disk's default, and what a setting may be. It takes this Mac's
    /// space only as it's filled.
    public static let defaultDiskGiB = 64
    public static let diskGiBRange = 64...2048
    /// A session's memory: the default, and what a setting may be, 0 (no
    /// limit) aside. One larger than the container's own never bites.
    public static let defaultSessionMemoryGiB = 24
    public static let sessionMemoryGiBRange = 1...1024
    /// The idle minutes' default, and what a setting may be: a minute to a
    /// day.
    public static let defaultIdleMinutes = 30
    public static let idleMinutesRange = 1...1440

    /// The default CPUs: eight, leaving two of this Mac's for itself.
    public static func defaultCPUs(cores: Int) -> Int { min(8, max(1, cores - 2)) }

    /// The most CPUs a setting may give it: all of this Mac's cores.
    public static func maximumCPUs(cores: Int) -> Int { max(cores, 1) }

    /// The most memory a setting may give it, in GiB: all of this Mac's
    /// less 4 (under the minimum on a Mac of less than 8 GiB, where no
    /// setting fits).
    public static func maximumMemoryGiB(physicalBytes: UInt64) -> Int { Int(physicalBytes >> 30) - 4 }

    /// Why `cpus` can't be set on a Mac of `cores`; nil when it can.
    public static func refusal(cpus: Int, cores: Int, named: String = "The Sessions container") -> String? {
        if cpus < minimumCPUs { return "\(named) needs at least \(minimumCPUs) CPU." }
        let most = maximumCPUs(cores: cores)
        if cpus > most { return "\(named) can have at most \(most) CPUs, this computer's cores." }
        return nil
    }

    /// Why `memoryGiB` can't be set on a Mac of `physicalBytes`; nil when it can.
    public static func refusal(memoryGiB: Int, physicalBytes: UInt64, named: String = "The Sessions container") -> String? {
        if memoryGiB < minimumMemoryGiB { return "\(named) needs at least \(minimumMemoryGiB) GiB of memory." }
        let most = maximumMemoryGiB(physicalBytes: physicalBytes)
        if memoryGiB > most {
            return "\(named) can have at most \(max(most, 0)) GiB of memory, this computer's \(physicalBytes >> 30) GiB less 4."
        }
        return nil
    }

    /// Why `diskGiB` can't be set; nil when it can.
    public static func refusal(diskGiB: Int, named: String = "The Sessions container") -> String? {
        guard !diskGiBRange.contains(diskGiB) else { return nil }
        return "\(named)'s disk is \(diskGiBRange.lowerBound) to \(diskGiBRange.upperBound) GiB."
    }

    /// The disk it starts with: the setting, within what one may be, or the default.
    public var resolvedDiskGiB: Int {
        diskGiB.map { min(max($0, Self.diskGiBRange.lowerBound), Self.diskGiBRange.upperBound) } ?? Self.defaultDiskGiB
    }

    /// Why `sessionMemoryGiB` can't be set; nil when it can.
    public static func refusal(sessionMemoryGiB: Int, named: String = "The Sessions container") -> String? {
        guard sessionMemoryGiB != 0, !sessionMemoryGiBRange.contains(sessionMemoryGiB) else { return nil }
        return "\(named)'s memory for each session is \(sessionMemoryGiBRange.lowerBound) to \(sessionMemoryGiBRange.upperBound) GiB, or 0 for no limit."
    }

    /// The most memory each session in it may use, in bytes; 0 for no limit.
    public var sessionMemoryBytes: UInt64 {
        UInt64(min(max(sessionMemoryGiB ?? Self.defaultSessionMemoryGiB, 0), Self.sessionMemoryGiBRange.upperBound)) << 30
    }

    /// Why `idleMinutes` can't be set; nil when it can.
    public static func refusal(idleMinutes: Int, named: String = "The Sessions container") -> String? {
        guard !idleMinutesRange.contains(idleMinutes) else { return nil }
        return "\(named)'s idle minutes are \(idleMinutesRange.lowerBound) to \(idleMinutesRange.upperBound)."
    }

    /// Why `gitEmail` can't be set; nil when it can. Never says it.
    public static func refusal(gitEmail: String) -> String? {
        let parts = gitEmail.split(separator: "@", omittingEmptySubsequences: false)
        let plain = gitEmail.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value != 0x7F && $0 != "<" && $0 != ">" }
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, plain, gitEmail.utf8.count <= 254 else {
            return "The admin container's commit email isn't an email address."
        }
        return nil
    }

    /// The default memory: half of what's free (and reclaimable) now, so
    /// this Mac's own apps keep the rest, at least
    /// `minimumMemoryGiB` and at most `defaultMemoryCapGiB`; half of all of
    /// it when what's free isn't known. Never more than all of it less 4 GiB.
    public static func defaultMemoryGiB(availableBytes: UInt64?, physicalBytes: UInt64) -> Int {
        let gib: UInt64 = 1 << 30
        let half = (availableBytes ?? physicalBytes) / 2 / gib
        let sized = min(UInt64(defaultMemoryCapGiB), max(UInt64(minimumMemoryGiB), half))
        let ceiling = physicalBytes / gib > 4 ? physicalBytes / gib - 4 : 1
        return Int(min(sized, ceiling))
    }

    /// The CPUs it starts with: the setting, within this Mac's, or the default.
    public func resolvedCPUs(cores: Int) -> Int {
        guard let cpus else { return Self.defaultCPUs(cores: cores) }
        return min(max(cpus, 1), max(cores, 1))
    }

    /// The memory it starts with, in GiB: the setting (at least 1, at most
    /// all of this Mac's less 4 GiB), or the default.
    public func resolvedMemoryGiB(availableBytes: UInt64?, physicalBytes: UInt64) -> Int {
        guard let memoryGiB else { return Self.defaultMemoryGiB(availableBytes: availableBytes, physicalBytes: physicalBytes) }
        let total = Int(physicalBytes >> 30)
        return min(max(memoryGiB, 1), max(total - 4, 1))
    }

    /// Whether `text` is a digest the override takes: `sha256:` and 64
    /// lowercase hex digits.
    public static func isImageDigest(_ text: String) -> Bool {
        guard text.hasPrefix("sha256:") else { return false }
        let hex = text.dropFirst("sha256:".count)
        return hex.count == 64 && hex.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// Its image set, or the release's where `new` has no address; else why
    /// it can't be.
    mutating func set(image new: ContainerImageSetting) -> String? {
        let new = new.trimmed
        if let refusal = new.refusal { return refusal }
        image = new.address.isEmpty ? nil : new
        return nil
    }

    /// What the key of `registry` is kept as with the server's secrets: by
    /// the registry's name, so another image's registry is never sent it.
    public static func imageKeyName(registry: String) -> String { "container-image-key/" + registry }

    /// The disks that stand, out of `disks`: each trimmed, dropped if its
    /// path isn't absolute, its place is refused, or its SHA-256 isn't one;
    /// the first of any whose places are the same or one inside the other
    /// kept; at most the maximum.
    public static func cleaned(disks: [ContainerReadOnlyDisk]) -> [ContainerReadOnlyDisk] {
        var kept: [ContainerReadOnlyDisk] = []
        for disk in disks.map(\.trimmed) {
            guard disk.path.hasPrefix("/"), ContainerReadOnlyDisk.refusal(place: disk.place) == nil,
                  ContainerReadOnlyDisk.isSHA256(disk.sha256),
                  !kept.contains(where: { ContainerReadOnlyDisk.isInOrOver(disk.place, $0.place) }),
                  kept.count < ContainerReadOnlyDisk.maximum
            else { continue }
            kept.append(disk)
        }
        return kept
    }

    /// Why `disk` can't be added to `disks` (its place taken or inside or over
    /// another's, the list full, a bad place or path, or a SHA-256 that isn't
    /// one); nil when it can.
    public static func refusal(adding disk: ContainerReadOnlyDisk, to disks: [ContainerReadOnlyDisk]) -> String? {
        let disk = disk.trimmed
        guard disk.path.hasPrefix("/") else { return "A read-only disk's file is on this Mac, by its whole path." }
        if let refusal = ContainerReadOnlyDisk.refusal(place: disk.place) { return refusal }
        guard ContainerReadOnlyDisk.isSHA256(disk.sha256) else { return "A read-only disk's checksum is a SHA-256: 64 hexadecimal digits." }
        if let clash = disks.first(where: { ContainerReadOnlyDisk.isInOrOver(disk.place, $0.place) }) {
            return clash.place == disk.place
                ? "A read-only disk is already mounted at \(disk.place)."
                : "A read-only disk can't be mounted at \(disk.place): it's inside or over \(clash.place), where another disk is."
        }
        if disks.count >= ContainerReadOnlyDisk.maximum { return "A container can have at most \(ContainerReadOnlyDisk.maximum) read-only disks." }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case enabled, cpus, memoryGiB, diskGiB, rosetta, boxes, sessionMemoryGiB, idleMinutes, imageDigest, image, checkouts, gitEmail, bazelrc, agentPrograms, disks
    }

    // Field by field: one missing, or not what it should be, reads as its
    // default (an image digest that isn't one is dropped: the release's
    // stands).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = ((try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil) ?? false
        cpus = ((try? c.decodeIfPresent(Int.self, forKey: .cpus)) ?? nil).flatMap { $0 > 0 ? $0 : nil }
        memoryGiB = ((try? c.decodeIfPresent(Int.self, forKey: .memoryGiB)) ?? nil).flatMap { $0 > 0 ? $0 : nil }
        diskGiB = ((try? c.decodeIfPresent(Int.self, forKey: .diskGiB)) ?? nil).flatMap { $0 > 0 ? $0 : nil }
        rosetta = ((try? c.decodeIfPresent(Bool.self, forKey: .rosetta)) ?? nil) ?? false
        boxes = ((try? c.decodeIfPresent(ContainerBoxes.self, forKey: .boxes)) ?? nil).flatMap { $0.refusal == nil ? $0 : nil }
        sessionMemoryGiB = ((try? c.decodeIfPresent(Int.self, forKey: .sessionMemoryGiB)) ?? nil).flatMap { Self.refusal(sessionMemoryGiB: $0) == nil ? $0 : nil }
        idleMinutes = ((try? c.decodeIfPresent(Int.self, forKey: .idleMinutes)) ?? nil).flatMap { $0 > 0 ? $0 : nil } ?? Self.defaultIdleMinutes
        let digest = ((try? c.decodeIfPresent(String.self, forKey: .imageDigest)) ?? nil)?.trimmingCharacters(in: .whitespaces)
        imageDigest = digest.flatMap { Self.isImageDigest($0) ? $0 : nil }
        let other = ((try? c.decodeIfPresent(ContainerImageSetting.self, forKey: .image)) ?? nil)?.trimmed
        image = other.flatMap { !$0.address.isEmpty && $0.refusal == nil ? $0 : nil }
        let folder = ((try? c.decodeIfPresent(String.self, forKey: .checkouts)) ?? nil)?.trimmingCharacters(in: .whitespaces)
        checkouts = folder.flatMap { $0.hasPrefix("/") && $0.count > 1 ? $0 : nil }
        let email = ((try? c.decodeIfPresent(String.self, forKey: .gitEmail)) ?? nil)?.trimmingCharacters(in: .whitespaces)
        gitEmail = email.flatMap { Self.refusal(gitEmail: $0) == nil ? $0 : nil }
        let lines = ((try? c.decodeIfPresent(String.self, forKey: .bazelrc)) ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines)
        bazelrc = lines.flatMap { $0.isEmpty ? nil : $0 }
        agentPrograms = ((try? c.decodeIfPresent([String: AgentProgramChoice].self, forKey: .agentPrograms)) ?? nil) ?? [:]
        let readOnly = ((try? c.decodeIfPresent([ContainerReadOnlyDisk].self, forKey: .disks)) ?? nil) ?? []
        disks = Self.cleaned(disks: readOnly)
    }
}

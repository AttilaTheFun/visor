// Where the Sessions container's files go: on the Visor volume, in
// `Containers/` (docs/containers.md). All of it can be thrown away and made
// again; what must survive is on Sessions, and the sessions' checkouts on
// Sources.
//
//   kernel/vmlinux, vmlinux.json        the kernel, and what it was checked against
//   store/                              Containerization's image store (content/, state.json)
//   store/initfs/<digest>.ext4          the init filesystem, unpacked from vminit
//   templates/journaled/<digest>-<GiB>.ext4  the agent image's root filesystem, unpacked
//                                       once, with a journal (those of before 0.114, in
//                                       templates/ itself, have none: used no more)
//   tools/<visor version>/              Visor's Linux programs, copied out of the app
//   sessions/rootfs.ext4, rootfs.json   the Sessions container's root filesystem (a clone
//                                       of the template) and the image it was cloned from
//   sessions/kept/<digest>-<GiB>.ext4   its disks of other images, set aside whole (.json:
//                                       each one's record); a person deletes them
//   sessions/boot.log                   the guest's console, each boot
//   sessions/logs/<process>.log         each process exec'd in it
//   sessions/trust/                     agent-proxy's authorities' certificates, staged
//                                       each boot (public; never a key)
//   sessions/agents/<program>/<version>/ the agents' programs Visor fetched for it, whole
//   admin/…                             the admin container's own, as sessions/ is

import DiskVolumes
import Foundation

public struct ContainerLayout: Equatable, Sendable {
    /// The container's folder on the Visor volume.
    public static let folderName = VisorFolders.containersName

    /// The Sessions container's own folder's name, and the admin one's.
    public static let sessions = "sessions"
    public static let admin = "admin"

    public var root: URL
    /// The folder of this container's own (`sessions`, `admin`); what's
    /// shared (the kernel, store, templates, tools) is the root's.
    public var container: String

    public init(root: URL, container: String = ContainerLayout.sessions) {
        self.root = root
        self.container = container
    }

    /// The containers' folder on the Visor volume as Visor finds it, for
    /// `container`, or an error naming Visor Disk Utility when it isn't
    /// mounted.
    public static func locate(_ volumes: DiskVolumes, container: String = ContainerLayout.sessions) throws -> ContainerLayout {
        let visor = volumes.visor
        guard visor.isReady else { throw ContainerAssetsError.noVisorVolume(visor.path) }
        return ContainerLayout(root: URL(fileURLWithPath: visor.path, isDirectory: true).appendingPathComponent(folderName, isDirectory: true),
                               container: container)
    }

    public var kernelFolder: URL { root.appendingPathComponent("kernel", isDirectory: true) }
    public var kernel: URL { kernelFolder.appendingPathComponent("vmlinux") }
    /// What the kernel was taken from and its own SHA-256 (KernelRecord).
    public var kernelRecord: URL { kernelFolder.appendingPathComponent("vmlinux.json") }

    /// Containerization's image store.
    public var store: URL { root.appendingPathComponent("store", isDirectory: true) }

    /// The init filesystem unpacked from vminit of that digest.
    public func initfs(digest: String) -> URL {
        store.appendingPathComponent("initfs", isDirectory: true).appendingPathComponent("\(Self.hex(digest)).ext4")
    }

    public var templates: URL { root.appendingPathComponent("templates", isDirectory: true) }

    /// Those with a journal: one without, in `templates` itself, is never
    /// cloned again.
    public var journaledTemplates: URL { templates.appendingPathComponent("journaled", isDirectory: true) }

    /// The image's root filesystem, unpacked once, at a size.
    public func template(image: ImageDigest, gib: UInt64 = ContainerPins.templateGiB) -> URL {
        journaledTemplates.appendingPathComponent("\(image.hex)-\(gib).ext4")
    }

    /// The size in a template's name (`template(image:gib:)`), the default
    /// where it has none.
    static func gib(ofTemplate name: String) -> Int {
        guard name.hasSuffix(".ext4"), let said = name.dropLast(".ext4".count).split(separator: "-").last, name.contains("-"),
              let gib = Int(said), gib > 0 else { return Int(ContainerPins.templateGiB) }
        return gib
    }

    public var toolsRoot: URL { root.appendingPathComponent("tools", isDirectory: true) }

    /// Visor's Linux programs for a version of Visor, or nil when the
    /// version can't be a folder's name (empty, `.`, `..`, or with a `/`).
    public func tools(version: String) -> URL? {
        guard !version.isEmpty, version != ".", version != "..", !version.contains("/"), !version.contains("\0") else { return nil }
        return toolsRoot.appendingPathComponent(version, isDirectory: true)
    }

    /// This container's own: its root filesystem, its record, its boot log
    /// and its processes' logs.
    public var ownFolder: URL { root.appendingPathComponent(container, isDirectory: true) }
    public var rootfs: URL { ownFolder.appendingPathComponent("rootfs.ext4") }
    /// Which image the root filesystem was cloned from (RootfsRecord).
    public var rootfsRecord: URL { ownFolder.appendingPathComponent("rootfs.json") }
    /// Its disks of other images, set aside (KeptDisk).
    public var keptFolder: URL { ownFolder.appendingPathComponent("kept", isDirectory: true) }

    func keptDisk(image: ImageDigest, gib: Int) -> KeptDisk {
        KeptDisk(file: keptFolder.appendingPathComponent("\(image.hex)-\(gib).ext4"), image: image, gib: gib)
    }

    /// A unique name for a disk set aside to recover from (damaged, or a New
    /// Disk): `<hex>-<gib>-recovery-…`, so the auto-return (which looks for
    /// `keptDisk`'s exact `<hex>-<gib>.ext4`) never brings it back.
    func keptRecoveryDisk(image: ImageDigest, gib: Int) -> KeptDisk {
        let stamp = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))"
        return KeptDisk(file: keptFolder.appendingPathComponent("\(image.hex)-\(gib)-recovery-\(stamp).ext4"), image: image, gib: gib, recovery: true)
    }

    /// A New Disk wanted: at its next start the container gets a fresh,
    /// empty disk, and the one there is set aside to recover from.
    public var newDiskMarker: URL { ownFolder.appendingPathComponent("new-disk.want") }

    static func record(ofKept file: URL) -> URL { file.deletingPathExtension().appendingPathExtension("json") }

    /// The disks set aside now.
    public func keptDisks() -> [KeptDisk] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: keptFolder.path)) ?? []
        return names.sorted().compactMap { name in
            guard name.hasSuffix(".ext4") else { return nil }
            // `<hex>-<gib>.ext4`, or `<hex>-<gib>-recovery-…ext4` for one set
            // aside to recover from.
            let parts = name.dropLast(".ext4".count).split(separator: "-")
            guard parts.count >= 2, let image = ImageDigest("sha256:" + String(parts[0])), let gib = Int(parts[1]), gib > 0 else { return nil }
            let recovery = parts.count >= 3 && parts[2] == "recovery"[...]
            return KeptDisk(file: keptFolder.appendingPathComponent(name), image: image, gib: gib, recovery: recovery)
        }
    }

    public var bootLog: URL { ownFolder.appendingPathComponent("boot.log") }
    public var logs: URL { ownFolder.appendingPathComponent("logs", isDirectory: true) }
    /// agent-proxy's authorities' certificates, shared read-only at
    /// ContainerEngine.trustInGuest.
    public var trust: URL { ownFolder.appendingPathComponent("trust", isDirectory: true) }

    /// The agents' programs fetched for it (AgentPackageStore), shared
    /// read-only at ContainerEngine.agentsInGuest.
    public var agents: URL { ownFolder.appendingPathComponent("agents", isDirectory: true) }

    /// A process's log, by its id (letters, digits, `-`, `_` and `.`; any
    /// other character a `_`).
    public func log(process id: String) -> URL {
        let safe = String(id.map { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) ? $0 : "_" })
        return logs.appendingPathComponent("\(safe.isEmpty || safe.hasPrefix(".") ? "_" + safe : safe).log")
    }

    /// A digest's hex digits (`sha256:` dropped).
    static func hex(_ digest: String) -> String {
        digest.hasPrefix("sha256:") ? String(digest.dropFirst("sha256:".count)) : digest
    }
}

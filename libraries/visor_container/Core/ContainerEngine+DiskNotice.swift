// The owner told, once, of a container's disk that has gone wrong
// (docs/containers.md, "Its disk, whole"): a push that says which container
// and what to do, and a dated line in its shared folder, for its agents and
// whoever looks later. What was said is kept in the disk's record, so a
// restart doesn't say it again and a new disk starts afresh.

import Foundation
import VisorProtocol

extension ContainerEngine {
    /// In the container's first shared folder.
    static let diskLogName = "container-disk.log"
    /// Said of a disk with errors: nothing after it is news. One that couldn't
    /// be read may have been so for a moment, and its errors are news yet.
    static let errorsSaid = "errors"

    /// `disk` as just read, said where it's news: its first error, or its
    /// `starting` found it not unmounted (once for each time that happened,
    /// told by when its superblock was `written`).
    func noticeDisk(_ disk: ContainerDisk, written: UInt32?, starting: Bool, _ layout: ContainerLayout) {
        let trouble: String
        if disk.errors > 0 {
            trouble = Self.errorsSaid
        } else if disk.unreadable {
            trouble = "unreadable"
        } else if starting, disk.foundMounted {
            trouble = Self.notUnmounted(written)
        } else { return }
        var record = RootfsRecord.read(layout.rootfsRecord)
        let said = record?.troubleSaid ?? (troubleSaid?.disk == record?.id ? troubleSaid?.words : nil)
        guard said != trouble, said != Self.errorsSaid else { return }
        keepSaid(trouble, &record, layout)
        context.tellOwner(Self.words(of: disk, container: context.name))
        let time = ISO8601DateFormatter().string(from: context.now())
        let what = disk.warning ?? "Its disk wasn't unmounted when its VM last ended. Its journal puts it in order."
        do {
            try Self.addLine("\(time) \(context.name): \(what)\n", to: context.sessionsOnHost + "/" + Self.diskLogName)
        } catch {
            context.log("container: \(Self.diskLogName) in its shared folder wasn't written: \(Self.describe(error))")
        }
    }

    /// The disk as a boot that failed left it, its VM gone: not unmounted
    /// then is Visor's own doing, and the next start (at once, where it's
    /// tried again without its read-only disks) doesn't announce it. Without
    /// a journal it is announced: files on it may be wrong all the same.
    func expectDiskOfFailedBoot(_ layout: ContainerLayout) {
        guard let header = DiskHeader.read(layout.rootfs), !header.clean, header.hasJournal, header.errors == 0 else { return }
        var record = RootfsRecord.read(layout.rootfsRecord)
        guard record?.troubleSaid != Self.errorsSaid else { return }
        keepSaid(Self.notUnmounted(header.written), &record, layout)
    }

    private static func notUnmounted(_ written: UInt32?) -> String { "not unmounted, \(written ?? 0)" }

    private func keepSaid(_ trouble: String, _ record: inout RootfsRecord?, _ layout: ContainerLayout) {
        troubleSaid = (record?.id, trouble)
        record?.troubleSaid = trouble
        do { try record?.write(layout.rootfsRecord) } catch {
            context.log("container: what was said of its disk couldn't be kept, so it may be said again: \(Self.describe(error))")
        }
    }

    /// Which container, and what to do.
    static func words(of disk: ContainerDisk, container name: String) -> String {
        let container = name == adminName ? "The Admin container" : "The Sessions container"
        guard disk.isSuspect else {
            return "\(container)'s disk wasn't closed cleanly, and its journal puts it in order. "
                + "If its files seem wrong, copy what matters on it to a shared folder first, then choose New Disk in Visor's Settings."
        }
        return "\(container)'s disk \(disk.unreadable || disk.errors > 0 ? "is" : "may be") damaged. "
            + "Copy what matters on it to a shared folder, then choose New Disk in Visor's Settings."
    }

    /// `line` added to the file at `path`, made if there's none. The folder is
    /// the agents' to write in, so what's there may be anything: only a plain
    /// file with one name is written to, never what a link or a pipe leads to.
    static func addLine(_ line: String, to path: String) throws {
        let file = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o644)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var found = stat()
        guard fstat(file, &found) == 0, found.st_mode & S_IFMT == S_IFREG, found.st_nlink == 1 else { throw POSIXError(.EINVAL) }
        try handle.write(contentsOf: Data(line.utf8))
    }
}

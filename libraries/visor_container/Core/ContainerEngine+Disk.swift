// The disk of a container that runs, looked after (docs/containers.md, "Its
// disk, whole"): written out every half a minute, so that a crash of Visor
// or the Mac loses little, and its header read before each start and every
// few minutes, for the errors its kernel has counted. Said in the status and
// the log; never repaired.

import Foundation
import VisorProtocol

extension ContainerEngine {
    /// After a write-out that failed, the next is this much later: one that
    /// hangs isn't joined by another each half a minute.
    static let writeOutPause: TimeInterval = 300
    /// A write-out that took this long is logged.
    static let slowWriteOut: Duration = .seconds(10)

    /// What the guest hasn't written yet, written.
    public func writeOutDisk() async {
        guard let machine, starting == nil, stopping == nil else { return }
        if let failed = writeOutFailed, context.now().timeIntervalSince(failed) < Self.writeOutPause { return }
        let running = generation, began = ContinuousClock.now
        do {
            try await Self.within(EndLimits.stopping.write) { try await machine.writeOut() }
            writeOutFailed = nil
            let took = ContinuousClock.now - began
            if took >= Self.slowWriteOut { context.log("container: its disk took \(took.components.seconds) s to be written out") }
        } catch {
            // Its stop says its own.
            guard running == generation else { return }
            if writeOutFailed == nil { note("its disk couldn't be written out while it runs: \(Self.describe(error))") }
            writeOutFailed = context.now()
        }
    }

    /// A disk's file is this big at least (a real one is GiBs); a smaller
    /// file isn't a disk, so a missing ext4 header on it says nothing.
    static let smallestRealDiskBytes = 1 << 20

    /// The disk's header read. Not `mounted`: before a start and after a
    /// stop, it says how it was left too; while it's mounted, only its
    /// errors tell anything. A real-sized disk whose header can't be read at
    /// all is the worst damage there is, and is said too.
    public func lookAtDisk(mounted: Bool = true) {
        guard !mounted || machine != nil, let layout else { return }
        var next: ContainerDisk
        let header = DiskHeader.read(layout.rootfs)
        if let header {
            next = ContainerDisk(journal: header.hasJournal, errors: header.errors, firstError: header.firstError?.timeIntervalSince1970,
                                 lastError: header.lastError?.timeIntervalSince1970,
                                 foundMounted: mounted ? disk?.foundMounted ?? false : !header.clean)
        } else {
            // No readable header: damaged if it's a real-sized disk; a tiny
            // file isn't one, and says nothing (leave the disk as it was).
            let bytes = (try? FileManager.default.attributesOfItem(atPath: layout.rootfs.path)[.size] as? Int) ?? 0
            guard bytes >= Self.smallestRealDiskBytes else { return }
            next = ContainerDisk(journal: false, unreadable: true)
        }
        // Set aside to recover from, rather than deleted, when it's replaced:
        // so where it's damaged, or a box was ever made on it.
        next.keptOnReplace = next.isSuspect || RootfsRecord.read(layout.rootfsRecord)?.hadBoxes == true
        // How it was left is its next start's to say: after a stop, the
        // stop's own error has been.
        noticeDisk(next, written: header?.written, starting: !mounted && starting != nil, layout)
        guard next != disk else { return }
        disk = next
        if let warning = next.warning {
            context.log("container: warning: \(warning) Files on it may be wrong. Copy what matters to a shared folder first: "
                        + "New Disk, or another size or image, in Settings, starts a fresh, empty disk and sets this one aside to recover from")
        } else if next.foundMounted {
            context.log("container: its disk wasn't unmounted when its VM last ended: its journal puts it in order")
        }
    }
}

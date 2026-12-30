// The one read-only disk's file being read now (VisorServer+ContainerReadOnlyDisks):
// adding a disk, or Check Again, reads the whole file for its SHA-256 off the
// server's actor, so the route answers at once. The reading runs on a detached
// task, which updates this job's progress (a Mutex, so the server's actor can
// read it while the reading thread writes it) and watches its cancel flag. The
// server keeps at most one of these at a time.

import Foundation
import Synchronization
import VisorProtocol

final class ReadOnlyDiskJob: Sendable {
    let place: String
    let path: String
    let kind: ContainerReadOnlyDiskWork.Kind
    /// The disk as asked for (its given SHA-256 and place), to find it afresh
    /// and validate it again once the reading is done.
    let disk: ContainerReadOnlyDisk
    let totalBytes: UInt64

    struct State {
        var bytesRead: UInt64 = 0
        var phase: ContainerReadOnlyDiskWork.Phase = .reading
        var message: String?
        var cancelled = false
    }
    private let state = Mutex(State())

    init(disk: ContainerReadOnlyDisk, kind: ContainerReadOnlyDiskWork.Kind, totalBytes: UInt64) {
        self.place = disk.place
        self.path = disk.path
        self.kind = kind
        self.disk = disk
        self.totalBytes = totalBytes
    }

    /// Called from the reading thread each chunk.
    func report(bytesRead: UInt64) { state.withLock { $0.bytesRead = bytesRead } }

    /// Whether Cancel was asked (read from the reading thread).
    var isCancelled: Bool { state.withLock { $0.cancelled } }

    func cancel() { state.withLock { $0.cancelled = true } }

    /// Mark the reading as failed, with why (shown until Cancel clears it).
    func fail(_ message: String) { state.withLock { $0.phase = .failed; $0.message = message } }

    /// What the status shows of it now.
    var work: ContainerReadOnlyDiskWork {
        let now = state.withLock { $0 }
        return ContainerReadOnlyDiskWork(place: place, path: path, kind: kind, phase: now.phase,
                                         bytesRead: now.bytesRead, totalBytes: totalBytes, message: now.message)
    }
}

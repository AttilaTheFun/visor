// The Sessions container's read-only disks, as the server serves them
// (docs/containers.md, "Read-only disks"): disk image files on this Mac a
// person adds in Settings, each attached read-only at a whole path in the
// container from its next start. Reading a file's SHA-256 is slow (a large
// disk is tens of gigabytes), far longer than a request may take, so adding
// and Check Again don't wait: the route validates at once and the reading
// goes on in the background, one at a time, its progress in the container
// status (ContainerStatus.readOnlyDiskWork), with Cancel.
//
//   POST /api/container/read-only-disks         {path, place, sha256}: add
//   POST /api/container/read-only-disks/remove  {place}: take out of the list
//   POST /api/container/read-only-disks/check   {place}: read the file afresh
//   POST /api/container/read-only-disks/cancel  : stop (or clear) the reading
//
// Each is an admin route, as every REST route is, and answers with the
// server's controls as they now are (ServerControls); the reading's progress
// is in the container status, which Settings polls. The file is never written,
// copied or deleted. The Sessions container's alone.

import Foundation
import VisorProtocol

extension VisorServer {
    /// `/api/container/read-only-disks…`.
    func routeContainerReadOnlyDisks(_ request: HTTPRequest, parts: [String], respond: @escaping (HTTPResponse) -> Void) {
        let sub = parts.count == 3 ? parts[2] : nil
        guard request.method == "POST", parts.count == 2 || ["remove", "check", "cancel"].contains(sub ?? "") else {
            return respond(HTTPResponse(404, "{\"error\":\"not found\"}"))
        }
        let fields = parseJSON(request.body)
        let problem: String?
        switch sub {
        case "cancel": problem = cancelReadOnlyDiskRead()
        case "remove": problem = removeReadOnlyDisk(place: fields?["place"].string)
        case "check": problem = checkReadOnlyDisk(place: fields?["place"].string)
        default: problem = addReadOnlyDisk(path: fields?["path"].string, place: fields?["place"].string, sha256: fields?["sha256"].string)
        }
        if let problem { return respond(HTTPResponse(400, Envelope.error(problem).encoded())) }
        respond(.json(controlsShown(to: request).json.encoded()))
    }

    /// Starts adding a read-only disk: validates it against the list and the
    /// shared folders, then reads its whole file in the background for the
    /// SHA-256. The identity (size, inode, ctime) kept is of the bytes hashed,
    /// so a changed file is told at a start without reading it again. Why it
    /// can't be started, or nil (the reading then shows in the status).
    func addReadOnlyDisk(path: String?, place: String?, sha256: String?) -> String? {
        guard let path, let place, let sha256 else {
            return "A read-only disk needs its file's path, its place in the container, and its SHA-256."
        }
        let disk = ContainerReadOnlyDisk(path: path, place: place, sha256: sha256, size: 0, inode: 0, ctimeNanos: 0).trimmed
        guard let reader = readOnlyDiskReader else { return Self.noContainerEngine }
        if let refusal = ContainerSettings.refusal(adding: disk, to: settings.container?.disks ?? []) { return refusal }
        if let busy = readingBusy() { return busy }
        if let under = underWritableShare(disk.path) { return under }
        let identity: ContainerReadOnlyDiskIdentity
        do { identity = try reader.identity(path: disk.path) } catch { return "\(error)" }
        if let bad = reader.ext4Problem(path: disk.path) { return bad }
        startReadingDisk(disk, kind: .add, reader: reader, totalBytes: identity.size)
        return nil
    }

    /// Takes the disk at `place` out of the list (the file is left alone).
    /// Why it can't be, or nil.
    func removeReadOnlyDisk(place: String?) -> String? {
        guard let place = place?.trimmingCharacters(in: .whitespaces), !place.isEmpty else { return "A place is required." }
        guard var container = settings.container, container.disks.contains(where: { $0.place == place }) else {
            return "No read-only disk is mounted at \(place)."
        }
        container.disks.removeAll { $0.place == place }
        var next = settings
        next.container = container
        settings = next
        Self.log("the Sessions container's read-only disk at \(place) was removed from the list")
        return nil
    }

    /// Starts Check Again on the disk at `place`: reads its file afresh in the
    /// background and, on a match, keeps its identity anew (so it attaches at
    /// the next start). Why it can't be started, or nil.
    func checkReadOnlyDisk(place: String?) -> String? {
        guard let place = place?.trimmingCharacters(in: .whitespaces), !place.isEmpty else { return "A place is required." }
        guard let container = settings.container, let disk = container.disks.first(where: { $0.place == place }) else {
            return "No read-only disk is mounted at \(place)."
        }
        guard let reader = readOnlyDiskReader else { return Self.noContainerEngine }
        if let busy = readingBusy() { return busy }
        if let under = underWritableShare(disk.path) { return under }
        let identity: ContainerReadOnlyDiskIdentity
        do { identity = try reader.identity(path: disk.path) } catch { return "\(error)" }
        if let bad = reader.ext4Problem(path: disk.path) { return bad }
        startReadingDisk(disk, kind: .check, reader: reader, totalBytes: identity.size)
        return nil
    }

    /// Stops the reading going on (or clears a finished, failed one). Nothing
    /// to stop is no error.
    func cancelReadOnlyDiskRead() -> String? {
        guard let job = readOnlyDiskJob else { return nil }
        job.cancel()
        readOnlyDiskJob = nil
        Self.log("the Sessions container: reading \(job.path) was cancelled")
        return nil
    }

    /// Why no reading can start now (one is going on), or nil. A finished,
    /// failed job doesn't block: starting a new read replaces it.
    private func readingBusy() -> String? {
        guard let job = readOnlyDiskJob, job.work.phase == .reading else { return nil }
        return "A read-only disk's file is being read (\(job.place)). Wait for it, or Cancel it, first."
    }

    /// Why a file at `path` can't be trusted read-only — it's where either
    /// container could write it (a shared folder of the Sessions or the admin
    /// container) or where Visor rewrites it (its own containers folder) — or
    /// nil. Without an engine there are none.
    private func underWritableShare(_ path: String) -> String? {
        let writable = (sessionsContainer?.shares.map(\.host) ?? [])
            + (adminContainer?.shares.map(\.host) ?? [])
            + (sessionsContainer?.reservedDiskFolders ?? [])
            + (adminContainer?.reservedDiskFolders ?? [])
        guard ContainerReadOnlyDisk.isUnderSharedFolder(path, folders: writable) else { return nil }
        return "That file is in a folder the container can write to, or that Visor rewrites, so it can't be trusted "
            + "read-only. Keep it outside the shared folders (Sessions and the checkouts' folder) and Visor's own containers folder."
    }

    /// Keeps the job and reads its file on a detached task, off this actor,
    /// reporting progress and watching for Cancel.
    private func startReadingDisk(_ disk: ContainerReadOnlyDisk, kind: ContainerReadOnlyDiskWork.Kind,
                                  reader: any ReadOnlyDiskReading, totalBytes: UInt64) {
        let job = ReadOnlyDiskJob(disk: disk, kind: kind, totalBytes: totalBytes)
        readOnlyDiskJob = job
        Self.log("the Sessions container: reading \(disk.path) for its SHA-256 (\(kind.rawValue))")
        Task.detached { [weak self] in
            do {
                let read = try reader.read(path: disk.path, progress: { job.report(bytesRead: $0) }, isCancelled: { job.isCancelled })
                await self?.readOnlyDiskRead(job, sha256: read.sha256, identity: read.identity, failure: nil)
            } catch is CancellationError {
                // Cancel already cleared the job; nothing to do.
            } catch {
                await self?.readOnlyDiskRead(job, sha256: nil, identity: nil, failure: "\(error)")
            }
        }
    }

    /// The reading finished: unless it was cancelled or replaced, take the
    /// settings afresh (they may have changed over a long read), validate the
    /// disk again, and commit it — or mark the job failed with why.
    func readOnlyDiskRead(_ job: ReadOnlyDiskJob, sha256: String?, identity: ContainerReadOnlyDiskIdentity?, failure: String?) {
        guard readOnlyDiskJob === job else { return }
        if let failure { return job.fail(failure) }
        guard let sha256, let identity else { return job.fail("The file couldn't be read.") }
        guard sha256 == job.disk.sha256 else {
            return job.fail("The file's checksum is \(sha256), not the \(job.disk.sha256) you gave. Check the file, or the checksum you have.")
        }
        var kept = job.disk
        (kept.size, kept.inode, kept.ctimeNanos) = (identity.size, identity.inode, identity.ctimeNanos)
        switch job.kind {
        case .add:
            if let refusal = ContainerSettings.refusal(adding: kept, to: settings.container?.disks ?? []) { return job.fail(refusal) }
            if let under = underWritableShare(kept.path) { return job.fail(under) }
            var next = settings
            var container = next.container ?? ContainerSettings()
            container.disks.append(kept)
            next.container = container
            settings = next
            Self.log("the Sessions container has a read-only disk at \(kept.place): there from its next start")
        case .check:
            guard var container = settings.container,
                  let index = container.disks.firstIndex(where: { $0.place == kept.place && $0.path == kept.path && $0.sha256 == kept.sha256 })
            else { return job.fail("The disk at \(job.disk.place) isn't in the list any more.") }
            container.disks[index] = kept
            var next = settings
            next.container = container
            settings = next
            Self.log("the Sessions container's read-only disk at \(kept.place) matches its checksum again: there from its next start")
        }
        readOnlyDiskJob = nil
    }
}

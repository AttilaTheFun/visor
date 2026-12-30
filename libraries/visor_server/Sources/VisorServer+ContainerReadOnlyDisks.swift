// The Sessions container's read-only disks, as the server serves them
// (docs/containers.md, "Read-only disks"): disk image files on this Mac a
// person adds in Settings, each attached read-only at a whole path in the
// container from its next start. Reading a file's checksum is slow (a large
// disk), so these are their own routes, done off the actor, rather than a
// field of PUT /api/settings.
//
//   POST /api/container/read-only-disks         {path, place, sha256}: add
//   POST /api/container/read-only-disks/remove  {place}: take out of the list
//   POST /api/container/read-only-disks/check   {place}: read the file afresh
//
// Each is an admin route, as every REST route is, and answers with the
// server's controls as they now are (ServerControls). The file is never
// written, copied or deleted. The Sessions container's alone.

import Foundation
import VisorProtocol

extension VisorServer {
    /// `/api/container/read-only-disks…`.
    func routeContainerReadOnlyDisks(_ request: HTTPRequest, parts: [String], respond: @escaping (HTTPResponse) -> Void) {
        let sub = parts.count == 3 ? parts[2] : nil
        guard request.method == "POST", parts.count == 2 || ["remove", "check"].contains(sub ?? "") else {
            return respond(HTTPResponse(404, "{\"error\":\"not found\"}"))
        }
        guard let fields = parseJSON(request.body) else {
            return respond(HTTPResponse(400, Envelope.error("A JSON object is required").encoded()))
        }
        Task {
            let problem: String?
            switch sub {
            case "remove": problem = removeReadOnlyDisk(place: fields["place"].string)
            case "check": problem = await checkReadOnlyDisk(place: fields["place"].string)
            default: problem = await addReadOnlyDisk(path: fields["path"].string, place: fields["place"].string, sha256: fields["sha256"].string)
            }
            if let problem { return respond(HTTPResponse(400, Envelope.error(problem).encoded())) }
            respond(.json(controls.json.encoded()))
        }
    }

    /// Adds a read-only disk: reads the whole file for its SHA-256, compares
    /// it with the one given, and keeps the file's identity (size, inode and
    /// change time) so a changed file is told at a start without reading it
    /// again. Why it can't be added, or nil.
    func addReadOnlyDisk(path: String?, place: String?, sha256: String?) async -> String? {
        guard let path, let place, let sha256 else {
            return "A read-only disk needs its file's path, its place in the container, and its SHA-256."
        }
        let disk = ContainerReadOnlyDisk(path: path, place: place, sha256: sha256, size: 0, inode: 0, changedAt: 0).trimmed
        let have = settings.container?.disks ?? []
        if let refusal = ContainerSettings.refusal(adding: disk, to: have) { return refusal }
        // The identity before and after hashing: the same means the file
        // didn't change while it was read, and what's kept is of the bytes
        // hashed.
        guard let before = try? ReadOnlyDiskFile.identity(path: disk.path) else {
            return "The file isn't on this Mac at \(disk.path)."
        }
        let digest = await Task.detached { try? ReadOnlyDiskFile.sha256(path: disk.path) }.value
        guard let digest else { return "The file at \(disk.path) couldn't be read." }
        guard let after = try? ReadOnlyDiskFile.identity(path: disk.path), after == before else {
            return "The file at \(disk.path) changed while it was read; try adding it again."
        }
        guard digest == disk.sha256 else {
            return "The file's checksum is \(digest), not the \(disk.sha256) you gave. Check the file, or the checksum you have."
        }
        var kept = disk
        (kept.size, kept.inode, kept.changedAt) = (after.size, after.inode, after.changedAt)
        var next = settings
        var container = next.container ?? ContainerSettings()
        container.disks.append(kept)
        next.container = container
        settings = next
        Self.log("the Sessions container has a read-only disk at \(kept.place): there from its next start")
        return nil
    }

    /// Takes the disk at `place` out of the list (the file is left alone).
    /// Why it can't be, or nil.
    func removeReadOnlyDisk(place: String?) -> String? {
        guard let place = place?.trimmingCharacters(in: .whitespaces) else { return "A place is required." }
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

    /// Reads the file of the disk at `place` afresh and compares its SHA-256
    /// with the one kept: on a match its identity is kept anew (so it attaches
    /// at the next start); else it stays off. Why it still doesn't match, or
    /// nil on a match.
    func checkReadOnlyDisk(place: String?) async -> String? {
        guard let place = place?.trimmingCharacters(in: .whitespaces) else { return "A place is required." }
        guard let container = settings.container, let disk = container.disks.first(where: { $0.place == place }) else {
            return "No read-only disk is mounted at \(place)."
        }
        guard let before = try? ReadOnlyDiskFile.identity(path: disk.path) else { return "The file isn't on this Mac at \(disk.path)." }
        let digest = await Task.detached { try? ReadOnlyDiskFile.sha256(path: disk.path) }.value
        guard let digest else { return "The file at \(disk.path) couldn't be read." }
        guard let after = try? ReadOnlyDiskFile.identity(path: disk.path), after == before else {
            return "The file at \(disk.path) changed while it was read; try Check Again."
        }
        guard digest == disk.sha256 else {
            return "The file at \(disk.path) still doesn't match its checksum (it's \(digest) now)."
        }
        var kept = disk
        (kept.size, kept.inode, kept.changedAt) = (after.size, after.inode, after.changedAt)
        var next = settings
        var c = container
        if let index = c.disks.firstIndex(where: { $0.place == place }) { c.disks[index] = kept }
        next.container = c
        settings = next
        Self.log("the Sessions container's read-only disk at \(place) matches its checksum again: there from its next start")
        return nil
    }
}

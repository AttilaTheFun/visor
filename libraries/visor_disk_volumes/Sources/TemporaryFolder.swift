// Visor's own folder in the Visor volume's tmp/ (VisorFolders.temporary),
// emptied at each start of the app: what a stop left there is of no use to
// the next one. Only that folder: the rest of tmp/ is other programs', who
// may be using it, and Visor can't tell. Through 0.116 all of tmp/ was
// emptied, without a word; what those versions left there themselves goes
// once, by name, as the folder is first made.
//
// Nothing an update still needs is in it: the new build is copied into
// place before it is started, and the one it replaced waits in the data
// folder (RelaunchWatchLock.backup), to be put back.
//
// Nothing outside the folder is reached. Every folder is opened by its name
// in the one before it, from the volume down, never through a symbolic
// link, seen to be on the volume's own disk, and emptied through that same
// descriptor: a link put in its place meanwhile changes nothing. A link
// inside is removed, never followed; a disk mounted inside is left alone,
// with the folders it is in.

import Foundation

public struct TemporaryFolder: Sendable {
    /// What emptying did: how many of the folder's own items went, and what
    /// couldn't be removed, or why nothing was.
    public struct Outcome: Equatable, Sendable {
        public var removed = 0
        /// Of an older version's, beside the folder.
        public var older = 0
        public var problems: [String] = []

        public init(removed: Int = 0, older: Int = 0, problems: [String] = []) {
            self.removed = removed
            self.older = older
            self.problems = problems
        }

        /// A line for the log; nil when there was nothing to do.
        public func words(_ folder: URL) -> String? {
            guard removed > 0 || older > 0 || !problems.isEmpty else { return nil }
            var line = "Visor's temporary folder \(folder.path) emptied at the start: \(Self.items(removed)) removed"
            if older > 0 { line += ", and \(Self.items(older)) an older version left beside it" }
            guard !problems.isEmpty else { return line }
            let more = problems.count > 5 ? " and \(problems.count - 5) more" : ""
            return line + "; left: " + problems.prefix(5).joined(separator: ", ") + more
        }

        private static func items(_ count: Int) -> String { "\(count) item\(count == 1 ? "" : "s")" }
    }

    /// The volume's root, and the folder's path in it.
    let volume: URL
    let path: [String]
    /// Which of the items beside the folder an older version left: nil,
    /// not one; else what in it is that version's (none named: all of it).
    let older: @Sendable (String) -> [String]?
    /// The disk an open folder is on: its own, or a test's.
    let disk: @Sendable (_ path: String, _ found: Int) -> Int

    public init(volume: URL, path: [String], older: @escaping @Sendable (String) -> [String]? = { _ in nil },
                disk: @escaping @Sendable (_ path: String, _ found: Int) -> Int = { $1 }) {
        self.volume = volume
        self.path = path
        self.older = older
        self.disk = disk
    }

    public var url: URL { path.reduce(volume) { $0.appendingPathComponent($1, isDirectory: true) } }

    /// The folder made where it's missing (this user's alone), and what is
    /// in it removed.
    public func emptied() -> Outcome {
        var outcome = Outcome()
        guard var parent = opened(volume.path, in: nil, at: volume.path) else {
            outcome.problems.append("\(volume.path) can't be opened")
            return outcome
        }
        defer { close(parent.descriptor) }
        let own = parent.disk
        var place = volume.path
        for (index, name) in path.enumerated() {
            place += "/" + name
            let made = mkdirat(parent.descriptor, name, 0o700) == 0
            guard let folder = opened(name, in: parent.descriptor, at: place) else {
                outcome.problems.append("\(place) isn't a folder that can be opened (a link, or a file?), so nothing was removed")
                return outcome
            }
            guard folder.disk == own else {
                close(folder.descriptor)
                outcome.problems.append("\(place) is on another disk, so nothing was removed")
                return outcome
            }
            if made, index == path.count - 1 { removeOlder(in: parent.descriptor, at: volume.path + "/" + path.dropLast().joined(separator: "/"), disk: own, &outcome) }
            close(parent.descriptor)
            parent = folder
        }
        guard let names = names(in: parent.descriptor) else {
            outcome.problems.append("\(place) can't be read")
            return outcome
        }
        for name in names where remove(name, in: parent.descriptor, at: place, disk: own, &outcome.problems) { outcome.removed += 1 }
        return outcome
    }

    /// What an older version left in the folder this one is in, by name.
    private func removeOlder(in parent: Int32, at place: String, disk own: Int, _ outcome: inout Outcome) {
        for name in names(in: parent) ?? [] {
            guard let parts = older(name) else { continue }
            guard !parts.isEmpty else {
                if remove(name, in: parent, at: place, disk: own, &outcome.problems) { outcome.older += 1 }
                continue
            }
            guard let folder = opened(name, in: parent, at: place + "/" + name) else { continue }
            defer { close(folder.descriptor) }
            guard folder.disk == own else { continue }
            let there = names(in: folder.descriptor) ?? []
            for part in parts where there.contains(part) {
                if remove(part, in: folder.descriptor, at: place + "/" + name, disk: own, &outcome.problems) { outcome.older += 1 }
            }
            // Gone too when nothing else is in it.
            _ = unlinkat(parent, name, AT_REMOVEDIR)
        }
    }

    /// `name` removed from the open folder `parent`, with what is in it;
    /// false when it, or part of it, stays. A folder is removed only once
    /// it's empty.
    private func remove(_ name: String, in parent: Int32, at place: String, disk own: Int, _ problems: inout [String]) -> Bool {
        let path = place + "/" + name
        var found = stat()
        guard fstatat(parent, name, &found, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return true }
            problems.append(path)
            return false
        }
        guard found.st_mode & S_IFMT == S_IFDIR else {
            if unlinkat(parent, name, 0) == 0 || errno == ENOENT { return true }
            problems.append(path)
            return false
        }
        guard let folder = opened(name, in: parent, at: path) else {
            problems.append(path)
            return false
        }
        defer { close(folder.descriptor) }
        guard folder.disk == own else {
            problems.append("\(path) (another disk)")
            return false
        }
        guard let names = names(in: folder.descriptor) else {
            problems.append(path)
            return false
        }
        var whole = true
        for each in names where !remove(each, in: folder.descriptor, at: path, disk: own, &problems) { whole = false }
        guard whole else { return false }
        if unlinkat(parent, name, AT_REMOVEDIR) == 0 { return true }
        problems.append(path)
        return false
    }

    /// The folder `name`, opened in `parent` (nil: by its full path), a link
    /// refused, and the disk it is on.
    private func opened(_ name: String, in parent: Int32?, at path: String) -> (descriptor: Int32, disk: Int)? {
        let descriptor = openat(parent ?? AT_FDCWD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var found = stat()
        guard fstat(descriptor, &found) == 0 else {
            close(descriptor)
            return nil
        }
        return (descriptor, disk(path, Int(truncatingIfNeeded: found.st_dev)))
    }

    /// What is in an open folder; nil when it can't be read.
    private func names(in folder: Int32) -> [String]? {
        // Its own, which closedir closes.
        let copy = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0 else { return nil }
        guard let stream = fdopendir(copy) else {
            close(copy)
            return nil
        }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                tuple.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: tuple.pointee)) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }
}

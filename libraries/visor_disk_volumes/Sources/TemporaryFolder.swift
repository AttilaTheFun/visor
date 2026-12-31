// Visor's own folder in the Visor volume's tmp/ (VisorFolders.temporary),
// emptied at each start of the app: what a stop left there is of no use to
// the next one. Only that folder: the rest of tmp/ is other programs', who
// may be using it, and Visor can't tell. Through 0.116 all of tmp/ was
// emptied, without a word.
//
// Nothing outside the folder is reached: it isn't emptied when it, or a
// folder on the way to it from the volume, is a symbolic link or on
// another disk; a link inside it is removed, never followed; and a disk
// mounted inside it is left alone, with the folders it is in.

import Foundation

public struct TemporaryFolder: Sendable {
    /// What emptying did: how many of the folder's own items went, and what
    /// couldn't be removed, or why nothing was.
    public struct Outcome: Equatable, Sendable {
        public var removed = 0
        public var problems: [String] = []

        public init(removed: Int = 0, problems: [String] = []) {
            self.removed = removed
            self.problems = problems
        }

        /// A line for the log; nil when there was nothing to do.
        public func words(_ folder: URL) -> String? {
            guard removed > 0 || !problems.isEmpty else { return nil }
            let left = problems.isEmpty ? "" : "; left: " + problems.prefix(5).joined(separator: ", ")
                + (problems.count > 5 ? " and \(problems.count - 5) more" : "")
            return "Visor's temporary folder \(folder.path) emptied at the start: \(removed) item\(removed == 1 ? "" : "s") removed\(left)"
        }
    }

    /// The volume's root, and the folder's path in it.
    let volume: URL
    let path: [String]
    /// A file's type and the disk it is on, its link not followed; nil when
    /// it isn't there.
    let look: @Sendable (URL) -> (type: FileAttributeType, disk: Int)?

    /// `path` under `volume`. `look` is `look(at:)`, or a test's.
    public init(volume: URL, path: [String],
                look: @escaping @Sendable (URL) -> (type: FileAttributeType, disk: Int)? = { TemporaryFolder.look(at: $0) }) {
        self.volume = volume
        self.path = path
        self.look = look
    }

    public var url: URL { path.reduce(volume) { $0.appendingPathComponent($1, isDirectory: true) } }

    /// The folder made where it's missing (this user's alone), and what is
    /// in it removed.
    public func emptied() -> Outcome {
        var outcome = Outcome()
        guard let root = look(volume), root.type == .typeDirectory else {
            outcome.problems.append("\(volume.path) isn't a folder")
            return outcome
        }
        var folder = volume
        for name in path {
            folder.appendPathComponent(name, isDirectory: true)
            if look(folder) == nil {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            guard let found = look(folder), found.type == .typeDirectory, found.disk == root.disk else {
                outcome.problems.append("\(folder.path) isn't a folder of the volume's own (a link, a file or another disk), so nothing was removed")
                return outcome
            }
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            outcome.problems.append("\(folder.path) can't be read")
            return outcome
        }
        for name in names where remove(folder.appendingPathComponent(name), disk: root.disk, problems: &outcome.problems) {
            outcome.removed += 1
        }
        return outcome
    }

    /// `item` removed, with what is in it; false when it, or part of it,
    /// stays. A folder goes by `rmdir`, which takes an empty one alone.
    private func remove(_ item: URL, disk: Int, problems: inout [String]) -> Bool {
        guard let found = look(item) else { return true }
        guard found.type == .typeDirectory else {
            if unlink(item.path) == 0 { return true }
            problems.append(item.path)
            return false
        }
        guard found.disk == disk else {
            problems.append("\(item.path) (another disk)")
            return false
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: item.path) else {
            problems.append(item.path)
            return false
        }
        var whole = true
        for name in names where !remove(item.appendingPathComponent(name), disk: disk, problems: &problems) { whole = false }
        guard whole else { return false }
        if rmdir(item.path) == 0 { return true }
        problems.append(item.path)
        return false
    }

    /// By Foundation's attributes, which are the file's own (lstat).
    public static func look(at url: URL) -> (type: FileAttributeType, disk: Int)? {
        guard let found = try? FileManager.default.attributesOfItem(atPath: url.path), let type = found[.type] as? FileAttributeType,
              let disk = (found[.systemNumber] as? NSNumber)?.intValue else { return nil }
        return (type, disk)
    }
}

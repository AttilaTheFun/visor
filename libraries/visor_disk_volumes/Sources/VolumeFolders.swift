// The Visor volume's top-level folders, each left out of Time Machine.
//
// Logan (13 Dec 2026): the Visor volume is left out of Time Machine
// automatically, at its creation. macOS 27 lets no app leave a whole volume
// out (`tmutil addexclusion` of a volume's root is refused, and `-v` needs
// root and is refused to what an app starts), but an item's own exclusion
// (the com_apple_backup_excludeItem attribute, `tmutil addexclusion` with no
// flag, or URLResourceValues' isExcludedFromBackup) is the person's to set,
// with no prompt. So each top-level folder is made and left out: Visor Disk
// Utility makes them all with the volume, and Visor makes any that's missing
// (and leaves out any that isn't) at each start. Only the empty root is left.

import Foundation

public enum VolumeFolders {
    /// The folders on the Visor volume: the containers' (VisorLayout's
    /// areas) and Visor's own (VisorFolders').
    public static let names: [String] = VisorArea.allCases.map(\.folderName)
        + [VisorFolders.dataName, "Caches", "Logs", "tmp", "run", VisorFolders.containersName]

    /// Each of `names` made under `volume` where it's missing, and left out
    /// of Time Machine where it isn't; then every other folder at the top
    /// left out too (one a person made by hand). What couldn't be done, for
    /// the log or a person; empty when all is well. `isExcluded` and
    /// `exclude` are a folder's check and change (tests give their own).
    @discardableResult
    public static func prepare(volume: URL, isExcluded: (URL) -> Bool = VolumeFolders.isExcluded,
                               exclude: (URL) throws -> Void = VolumeFolders.exclude) -> [String] {
        let files = FileManager.default
        var problems: [String] = []
        for name in names {
            let folder = volume.appendingPathComponent(name, isDirectory: true)
            do {
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                problems.append("\(folder.path) couldn't be made: \(error.localizedDescription)")
            }
        }
        for folder in topFolders(volume) where !isExcluded(folder) {
            do {
                try exclude(folder)
            } catch {
                problems.append("\(folder.path) couldn't be left out of Time Machine: \(error.localizedDescription)")
            }
        }
        return problems
    }

    /// The folders at the top of `volume` that Time Machine would back up.
    public static func included(volume: URL, isExcluded: (URL) -> Bool = VolumeFolders.isExcluded) -> [String] {
        topFolders(volume).filter { !isExcluded($0) }.map(\.lastPathComponent)
    }

    /// The folders at the top of `volume`, but the system's own (`.Trashes`,
    /// `.fseventsd`, `.Spotlight-V100` and the like: anything starting
    /// with a dot).
    static func topFolders(_ volume: URL) -> [URL] {
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: volume.path)) ?? []
        return names.sorted().filter { !$0.hasPrefix(".") }.compactMap { name in
            let url = volume.appendingPathComponent(name, isDirectory: true)
            var isFolder: ObjCBool = false
            return files.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue ? url : nil
        }
    }

    /// Whether Time Machine leaves the item out by its own exclusion.
    public static func isExcluded(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true
    }

    /// The item left out of Time Machine by its own exclusion.
    public static func exclude(_ url: URL) throws {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}

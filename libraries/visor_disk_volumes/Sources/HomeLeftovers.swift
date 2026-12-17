// What Visor left in the home folder from before its volume, once its data
// is on the Visor volume: the old data folder (Application Support/Visor,
// where moved-in sessions' working folders stayed, and the speech models
// before 0.89), the old caches' folder (Application Support/<bundle id>),
// logs that weren't moved, and `~/.visor`. Found, never removed by itself:
// Settings › General lists them, with what's in each, and moves one to the
// Trash when asked. Visor keeps nothing outside its volume and its container
// (docs/sandboxed.md). Foundation alone: tested on Linux.

import Foundation

/// One thing Visor left in the home folder.
public struct HomeLeftover: Equatable, Sendable, Identifiable {
    /// Its path.
    public var path: String
    /// Its size on disk, files and folders in it counted (0 when not measured).
    public var bytes: Int64
    /// Whether it holds session working folders (the old data folder's
    /// `Sessions/`, not empty): work that may be only there.
    public var holdsSessions: Bool

    public var id: String { path }

    public init(path: String, bytes: Int64, holdsSessions: Bool) {
        self.path = path
        self.bytes = bytes
        self.holdsSessions = holdsSessions
    }
}

extension VisorFolders {
    /// What Visor left in the home folder, when its data is on the volume
    /// (none without the volume: the home folder is where its data is
    /// then). Each measured when `measuring`.
    public func homeLeftovers(bundleID: String, measuring: Bool = true) -> [HomeLeftover] {
        guard onVolume else { return [] }
        let files = FileManager.default
        let home = URL(fileURLWithPath: self.home, isDirectory: true)
        let candidates = [legacyData, home.appendingPathComponent("Library/Application Support", isDirectory: true).appendingPathComponent(bundleID, isDirectory: true)]
            + Self.logNames.map { legacyLogs.appendingPathComponent($0) }
            + [home.appendingPathComponent(".visor", isDirectory: true)]
        return candidates.compactMap { url in
            guard files.fileExists(atPath: url.path) else { return nil }
            let sessions = url == legacyData ? url.appendingPathComponent("Sessions", isDirectory: true) : nil
            let holdsSessions = sessions.map { folder in
                ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).contains { !$0.hasPrefix(".") }
            } ?? false
            return HomeLeftover(path: url.path, bytes: measuring ? Self.size(of: url) : 0, holdsSessions: holdsSessions)
        }
    }

    /// The bytes of `url`, a file or everything in a folder.
    static func size(of url: URL) -> Int64 {
        let files = FileManager.default
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: url.path, isDirectory: &isFolder) else { return 0 }
        guard isFolder.boolValue else {
            return (try? files.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        if let walk = files.enumerator(at: url, includingPropertiesForKeys: keys) {
            for case let file as URL in walk {
                guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}

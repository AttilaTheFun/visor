// A socket file as one listener bound it: its device and inode. Restarts
// may overlap (an update's relaunch watch, a launchd KeepAlive restart
// while the old process is still exiting, two copies of the app at once),
// and each new listener replaces the file at its path with its own. An old
// listener's teardown then removes the file only if it is still the one it
// bound, never the new listener's (which would leave every client and
// wrapper that dials that path with nothing there).

import Foundation

public struct SocketFileIdentity: Equatable, Sendable {
    public let device: UInt64
    public let inode: UInt64

    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    /// The socket file at `path` now, or nil when there's none (or it isn't
    /// a socket). A link isn't followed.
    public static func of(_ path: String) -> SocketFileIdentity? {
        // Foundation's attributes are the file's own (lstat): a link isn't
        // followed.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeSocket,
              let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        return SocketFileIdentity(device: device, inode: inode)
    }

    /// `path` removed if it is still the socket file `bound` (this
    /// listener's), and left alone otherwise: another listener's, or none.
    /// Whether it was removed.
    @discardableResult
    public static func remove(_ path: String, ifStill bound: SocketFileIdentity?) -> Bool {
        guard let bound, of(path) == bound else { return false }
        return (try? FileManager.default.removeItem(atPath: path)) != nil
    }
}

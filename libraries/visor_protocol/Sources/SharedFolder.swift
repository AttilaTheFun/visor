// A folder a container shares: where it is on the host and where its guest
// sees it. The same path on both until the Visor volume holds everything
// (DiskVolumes' VisorLayout): then `/Volumes/Visor/Sessions` on the host is
// `/Volumes/Sessions` in the guest. What agents are told, and what the
// sessions' store and Claude's project keys keep, is the guest's path; the
// host's is for the server's own reading and writing of the same files.

public struct SharedFolder: Equatable, Hashable, Sendable {
    public var host: String
    public var guest: String

    public init(host: String, guest: String) {
        self.host = Self.trimmed(host)
        self.guest = Self.trimmed(guest)
    }

    /// One at the same path on both.
    public init(_ path: String) {
        self.init(host: path, guest: path)
    }

    /// The host's path of `path` in the guest, when it's this folder or in
    /// it (with no `..` to leave it); nil otherwise.
    public func host(forGuest path: String) -> String? {
        Self.rest(of: path, under: guest).map { host + $0 }
    }

    /// The guest's path of `path` on the host, when it's this folder or in
    /// it; nil otherwise.
    public func guest(forHost path: String) -> String? {
        Self.rest(of: path, under: host).map { guest + $0 }
    }

    /// What follows `folder` in `path` ("" for the folder itself, else
    /// "/…"), at a component's edge; nil when `path` isn't in it.
    static func rest(of path: String, under folder: String) -> String? {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        let path = trimmed(path)
        if path == folder { return "" }
        let base = folder == "/" ? "" : folder
        guard path.hasPrefix(base + "/") else { return nil }
        return String(path.dropFirst(base.count))
    }

    static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

extension Array where Element == SharedFolder {
    /// The host's path of a guest's `path` in one of them (the deepest that
    /// holds it); nil when none does.
    public func host(forGuest path: String) -> String? {
        compactMap { folder in folder.host(forGuest: path).map { (folder.guest.count, $0) } }.max { $0.0 < $1.0 }?.1
    }

    /// The guest's path of a host's `path` in one of them (the deepest that
    /// holds it); nil when none does.
    public func guest(forHost path: String) -> String? {
        compactMap { folder in folder.guest(forHost: path).map { (folder.host.count, $0) } }.max { $0.0 < $1.0 }?.1
    }
}

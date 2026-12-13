// Where the containers' folders are: Sessions, Sources and Admin, each a
// folder on the host and a path in the guest.
//
// Two layouts:
//
//   one volume (from 0.83)                      separate volumes (0.65 to 0.82)
//   host                      guest             host and guest alike
//   /Volumes/Visor/Sessions   /Volumes/Sessions /Volumes/Sessions
//   /Volumes/Visor/Sources    /Volumes/Sources  /Volumes/Sources
//   /Volumes/Visor/Admin      /Volumes/Admin    /Volumes/Admin
//
// Agents see the guest's paths in either: the sessions' store and Claude's
// project keys keep them, and the server maps one to the host's folder
// (host(forGuest:)) when it touches what's in it. With separate volumes the
// two are the same path, as they always were, so nothing changes until a
// Mac has one volume. Foundation alone: the same on Linux, where its tests
// run.

import Foundation

/// One of the folders a container mounts.
public enum VisorArea: String, CaseIterable, Sendable {
    /// The sessions' working folders, the container's Claude folder and
    /// staged exports.
    case sessions
    /// The checkouts.
    case sources
    /// The admin container's alone: its sessions' folders, clones and Claude
    /// folder. The Sessions container never mounts it.
    case admin

    /// Its folder's name on the Visor volume, and its path's last part in the
    /// guest.
    public var folderName: String {
        switch self {
        case .sessions: "Sessions"
        case .sources: "Sources"
        case .admin: "Admin"
        }
    }

    /// Where a container mounts it, in either layout's guest: what agents
    /// see.
    public var guestPath: String { "/Volumes/\(folderName)" }

    /// The volume that held it before one volume.
    public var separateRole: VolumeRole {
        switch self {
        case .sessions: .sessions
        case .sources: .sources
        case .admin: .admin
        }
    }
}

public struct VisorLayout: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        /// Everything on the Visor volume, in its folders.
        case oneVolume = "one-volume"
        /// Sessions, Sources and Admin volumes of their own.
        case separateVolumes = "separate-volumes"
    }

    public var kind: Kind
    /// Each area's folder on the host.
    public var hosts: [VisorArea: String]
    /// Each area's path in the guest.
    public var guests: [VisorArea: String]

    public init(kind: Kind, hosts: [VisorArea: String], guests: [VisorArea: String]) {
        self.kind = kind
        self.hosts = hosts.mapValues(Self.trimmed)
        self.guests = guests.mapValues(Self.trimmed)
    }

    /// One volume at `visor` (its mount point): each area a folder on it,
    /// at its usual path in the guest.
    public static func oneVolume(at visor: String) -> VisorLayout {
        let root = trimmed(visor)
        var hosts: [VisorArea: String] = [:]
        var guests: [VisorArea: String] = [:]
        for area in VisorArea.allCases {
            hosts[area] = "\(root)/\(area.folderName)"
            guests[area] = area.guestPath
        }
        return VisorLayout(kind: .oneVolume, hosts: hosts, guests: guests)
    }

    /// The separate volumes as found: each at its path, the same in the
    /// guest (as before one volume).
    public static func separateVolumes(_ volumes: DiskVolumes) -> VisorLayout {
        var paths: [VisorArea: String] = [:]
        for area in VisorArea.allCases { paths[area] = volumes[area.separateRole].path }
        return VisorLayout(kind: .separateVolumes, hosts: paths, guests: paths)
    }

    /// The layout this Mac has. A separate Sessions volume that's mounted
    /// wins: a Mac that still has one hasn't moved to one volume. Else a
    /// mounted Visor volume is the one volume. Else (nothing mounted yet,
    /// or no volumes) the separate volumes where they'd be, as before.
    public static func locate(_ volumes: DiskVolumes) -> VisorLayout {
        if !volumes.sessions.isMounted, volumes.visor.isMounted {
            return oneVolume(at: volumes.visor.path)
        }
        return separateVolumes(volumes)
    }

    /// An area's folder on the host.
    public func host(_ area: VisorArea) -> String { hosts[area] ?? area.guestPath }

    /// An area's folder on the host when Visor can use it: on one volume, the
    /// Visor volume's folder (the volume is mounted, or this isn't the
    /// layout); with separate volumes, the area's volume when it's mounted.
    public func readyHost(_ area: VisorArea, in volumes: DiskVolumes) -> String? {
        kind == .oneVolume ? host(area) : volumes[area.separateRole].readyPath
    }

    /// An area's path in the guest.
    public func guest(_ area: VisorArea) -> String { guests[area] ?? area.guestPath }

    /// The host's path of a guest's path in one of the areas (the area's
    /// folder itself, or anything in it); nil for a path in none.
    public func host(forGuest path: String) -> String? {
        Self.mapped(path, from: guests, to: hosts)
    }

    /// The guest's path of a host's path in one of the areas' folders; nil
    /// for a path in none.
    public func guest(forHost path: String) -> String? {
        Self.mapped(path, from: hosts, to: guests)
    }

    /// The area a guest's path is in, if any.
    public func area(ofGuest path: String) -> VisorArea? {
        Self.match(path, in: guests)?.area
    }

    /// `path` with its area's prefix in `from` swapped for the same area's in
    /// `to`. The longest prefix wins, matched at a path component's edge
    /// (`/Volumes/SessionsX` isn't in `/Volumes/Sessions`).
    private static func mapped(_ path: String, from: [VisorArea: String], to: [VisorArea: String]) -> String? {
        guard let (area, rest) = match(path, in: from), let base = to[area] else { return nil }
        return base + rest
    }

    private static func match(_ path: String, in prefixes: [VisorArea: String]) -> (area: VisorArea, rest: String)? {
        let path = trimmed(path)
        let matches = VisorArea.allCases.compactMap { area -> (area: VisorArea, prefix: String)? in
            guard let prefix = prefixes[area], path == prefix || path.hasPrefix(prefix + "/") else { return nil }
            return (area, prefix)
        }
        guard let best = matches.max(by: { $0.prefix.count < $1.prefix.count }) else { return nil }
        return (best.area, String(path.dropFirst(best.prefix.count)))
    }

    static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

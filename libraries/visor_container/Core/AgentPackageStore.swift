// The agents' programs Visor fetched for the containers, on the Visor volume:
// `Containers/<container>/agents/<program>/<version>/`, each a whole package,
// shared with that container read-only. A version is there once it has been fetched, checked
// against the registry's signature, unpacked, and has said its version;
// until then it's in a folder no one is offered, which goes when it fails or
// at the next start.

import Crypto
import Foundation

public actor AgentPackageStore {
    /// More than any version has needed (Codex, the bigger, is 170 MB packed
    /// and 440 unpacked).
    static let mostPacked: Int64 = 1 << 30
    static let mostUnpacked: Int64 = 3 << 30
    /// Left free on the volume, which the containers' disks are on too.
    static let kept: Int64 = 2 << 30
    /// What a fetch under way is called until it's whole.
    static let partial = ".partial-"

    public nonisolated let root: URL
    private let source: any AgentPackageSource
    private let registry: URL
    private let keys: [String: String]
    private let free: @Sendable (URL) -> Int64?

    public init(root: URL, source: any AgentPackageSource) {
        self.init(root: root, source: source, registry: AgentPackage.registry, keys: AgentPackageRelease.npmKeys, free: { Self.free($0) })
    }

    /// With a registry, keys and free space of a test's own.
    init(root: URL, source: any AgentPackageSource, registry: URL, keys: [String: String], free: @escaping @Sendable (URL) -> Int64?) {
        self.root = root
        self.source = source
        self.registry = registry
        self.keys = keys
        self.free = free
    }

    /// The newest version published. Nothing is fetched but its number.
    public func newest(_ package: AgentPackage) async throws -> String {
        struct Latest: Decodable { var version: String }
        let said = try await source.read(AgentPackage.about(package.main, "latest", registry: registry), limit: 4 << 20)
        guard let latest = try? JSONDecoder().decode(Latest.self, from: said) else { throw AgentPackageError.unreadable }
        guard AgentPackage.isVersion(latest.version) else { throw AgentPackageError.notAVersion(latest.version) }
        return latest.version
    }

    /// The versions there, the newest first.
    public nonisolated func versions(_ package: AgentPackage) -> [String] {
        let folder = root.appendingPathComponent(package.rawValue)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { AgentPackage.isVersion($0) && FileManager.default.isExecutableFile(atPath: program(package, $0).path) }
            .sorted { AgentPackage.isNewer($0, than: $1) }
    }

    public nonisolated func program(_ package: AgentPackage, _ version: String) -> URL {
        root.appendingPathComponent(package.rawValue).appendingPathComponent(version).appendingPathComponent(package.program)
    }

    /// Fetches `version`, unless it's there. `says` runs the program at a
    /// path under `root` with `--version`, where it will run, and gives what
    /// it printed: the first time anything of the package runs.
    public func fetch(_ package: AgentPackage, _ version: String, says: @Sendable (String) async throws -> String) async throws {
        guard AgentPackage.isVersion(version) else { throw AgentPackageError.notAVersion(version) }
        guard !versions(package).contains(version) else { return }
        let published = package.published(version)
        let about = try await source.read(AgentPackage.about(published.name, published.version, registry: registry), limit: 4 << 20)
        guard let release = try? JSONDecoder().decode(AgentPackageRelease.self, from: about) else { throw AgentPackageError.unreadable }
        let digest = try release.signedDigest(name: published.name, version: published.version, keys: keys)
        guard release.dist.tarball.scheme == registry.scheme, release.dist.tarball.host == registry.host else { throw AgentPackageError.unreadable }

        let files = FileManager.default
        let home = root.appendingPathComponent(package.rawValue, isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        // Its size isn't signed: a guess for the check beforehand, no more.
        let unpacked = min(max(release.dist.unpackedSize ?? 0, 500_000_000), Self.mostUnpacked)
        let needed = unpacked * 3 / 2 + Self.kept
        if let free = free(home), free < needed { throw AgentPackageError.noRoom(needed: needed, free: free) }

        let name = Self.partial + UUID().uuidString
        let partial = home.appendingPathComponent(name, isDirectory: true)
        let archive = home.appendingPathComponent(name + ".tgz")
        defer {
            try? files.removeItem(at: archive)
            try? files.removeItem(at: partial)
        }
        try await source.download(release.dist.tarball, to: archive, limit: Self.mostPacked)
        guard try Self.sha512(of: archive) == digest else { throw AgentPackageError.wrongFile }
        try files.createDirectory(at: partial, withIntermediateDirectories: false)
        try await AgentPackageArchive.unpack(archive, into: partial, limit: Self.mostUnpacked)
        guard files.isExecutableFile(atPath: partial.appendingPathComponent(package.program).path) else { throw AgentPackageError.noProgram }

        let said = try await says("\(package.rawValue)/\(name)/\(package.program)").trimmingCharacters(in: .whitespacesAndNewlines)
        guard said.split(whereSeparator: \.isWhitespace).contains(Substring(version)) else {
            throw AgentPackageError.saysAnother(String(said.prefix(80)))
        }
        try files.moveItem(at: partial, to: home.appendingPathComponent(version, isDirectory: true))
    }

    /// Removes the versions fetched here but for `keeping`, and what a fetch
    /// broken off left. At a start, before any fetch.
    public func tidy(_ package: AgentPackage, keeping: Set<String>) {
        let home = root.appendingPathComponent(package.rawValue, isDirectory: true)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        where name.hasPrefix(Self.partial) || (AgentPackage.isVersion(name) && !keeping.contains(name)) {
            try? FileManager.default.removeItem(at: home.appendingPathComponent(name))
        }
    }

    private static func sha512(of file: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA512()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return Data(hasher.finalize())
    }

    private static func free(_ folder: URL) -> Int64? {
        ((try? FileManager.default.attributesOfFileSystem(forPath: folder.path))?[.systemFreeSize] as? NSNumber)?.int64Value
    }
}

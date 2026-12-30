// ContainerAssets' fetching and unpacking on a Mac: the kernel's archive
// over URLSession and taken apart with Containerization's ArchiveReader
// (zstd), images pulled into Containerization's ImageStore, the init
// filesystem made by InitImage, and the agent image's root filesystem by
// EXT4Unpacker. None of it needs Virtualization: it runs in a macOS VM too.

import Containerization
import ContainerizationArchive
import ContainerizationExtras
import ContainerizationError
import ContainerizationOCI
import Foundation
import NIOSSL
import VisorContainerCore

public actor ContainerizationBackend: ContainerAssetBackend {
    /// One store per folder, kept: two over the same folder would each
    /// keep its own references.
    private var stores: [URL: (images: ImageStore, content: LocalContentStore)] = [:]

    public init() {}

    /// Apple silicon's Linux: what the container runs.
    static let platform = ContainerizationOCI.Platform(arch: "arm64", os: "linux")

    public func download(_ url: URL, to destination: URL) async throws {
        let (file, response) = try await URLSession.visorEphemeral.download(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: file)
            throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "\(url) answered \(http.statusCode)"])
        }
        try FileManager.default.moveItem(at: file, to: destination)
    }

    public func extract(member: String, from archive: URL, to destination: URL) async throws {
        let reader = try ArchiveReader(file: archive)
        guard let (_, data) = try? reader.extractFile(path: member) else { throw ContainerAssetsError.memberMissing(member) }
        try data.write(to: destination)
    }

    public func pull(_ reference: String, store: URL, access: ImageAccess?) async throws -> [String] {
        let image = if let access, try await self.store(store).getOrNil(reference: reference) == nil {
            try await pull(reference, store: store, with: access)
        } else {
            try await self.store(store).get(reference: reference, pull: true)
        }
        var digests = [image.digest]
        // An image pushed as one manifest is kept under an index the store
        // made for it: the manifest's digest is the one pinned.
        if let index = try? await image.index() { digests += index.manifests.map(\.digest) }
        return digests
    }

    /// The image pulled with its registry's own key and authority, which
    /// ImageStore's `pull` can't take: its steps, with a client of ours.
    /// The authority given is the only one trusted, not one more.
    private func pull(_ reference: String, store folder: URL, with access: ImageAccess) async throws -> Containerization.Image {
        var tls = TLSConfiguration.makeClientConfiguration()
        if let authority = access.authority {
            guard let certificates = try? NIOSSLCertificate.fromPEMBytes(Array(authority.utf8)), certificates.count == 1 else {
                throw ContainerAssetsError.badAuthority
            }
            tls.trustRoots = .certificates(certificates)
        }
        let hasKey = !access.key.isEmpty
        // A key goes straight to its registry: the Mac's own TLS checks that
        // the certificate is for the registry's name.
        if hasKey, let domain = try Reference.parse(reference).resolvedDomain, let host = URL(string: "https://\(domain)")?.host,
           ProxyUtils.proxyFromEnvironment(scheme: "https", host: host) != nil {
            throw ContainerAssetsError.registryKeyThroughProxy(registry: domain)
        }
        let client = try RegistryClient(reference: reference, auth: hasKey ? BasicAuthentication(username: access.user, password: access.key) : nil,
                                        tlsConfiguration: tls)
        let parsed = try Reference.parse(reference)
        guard let digest = parsed.digest else { throw ContainerAssetsError.noImagePinned }
        let store = try stores(folder)
        let session = try await store.content.newIngestSession()
        do {
            let root: Descriptor
            do {
                root = try await client.resolve(name: parsed.path, tag: digest)
            } catch where !(error is RegistryClient.Error || error is ContainerizationError || error is CancellationError) {
                // The connection's own words are a number, or a class's name.
                throw ContainerAssetsError.registryNotReached(registry: parsed.domain ?? reference, ownAuthority: access.authority != nil, why: "\(error)")
            }
            let index = try await ImageStore.ImportOperation(name: parsed.path, contentStore: store.content, client: client, ingestDir: session.ingestDir)
                .import(root: root, matcher: { $0.os == Self.platform.os && $0.architecture == Self.platform.architecture })
            try await store.content.completeIngestSession(session.id)
            return try await store.images.create(description: .init(reference: reference, descriptor: index))
        } catch {
            try? await store.content.cancelIngestSession(session.id)
            if case RegistryClient.Error.invalidStatus(_, let status, _) = error, status == .unauthorized || status == .forbidden {
                throw ContainerAssetsError.registryRefused(registry: parsed.domain ?? reference, hadKey: hasKey)
            }
            throw error
        }
    }

    public func unpackInitfs(_ reference: String, store: URL, to destination: URL) async throws {
        let image = try await self.store(store).get(reference: reference)
        _ = try await InitImage(image: image).initBlock(at: destination, for: .linuxArm)
    }

    public func unpackRootfs(_ reference: String, store: URL, to destination: URL, capacityBytes: UInt64) async throws {
        let image = try await self.store(store).get(reference: reference)
        // With a journal: a VM that ends without unmounting it (a crash, a
        // power cut) leaves it whole. Its metadata is written after the
        // data it's of (ordered), as Linux's own default.
        _ = try await EXT4Unpacker(capacityInBytes: capacityBytes, journal: .init(defaultMode: .ordered)).unpack(image, for: Self.platform, at: destination)
    }

    /// The image's own process settings (its environment, working folder,
    /// user), linux/arm64's; nil when it has none.
    func imageConfig(_ reference: String, store: URL) async throws -> ImageConfig? {
        let image = try await self.store(store).get(reference: reference)
        return try await image.config(for: Self.platform).config
    }

    private func store(_ folder: URL) throws -> ImageStore { try stores(folder).images }

    private func stores(_ folder: URL) throws -> (images: ImageStore, content: LocalContentStore) {
        let key = folder.standardizedFileURL
        if let kept = stores[key] { return kept }
        // Where ImageStore puts its own (`content`), kept to pull into.
        let content = try LocalContentStore(path: key.appendingPathComponent("content"))
        let made = (images: try ImageStore(path: key, contentStore: content), content: content)
        stores[key] = made
        return made
    }
}

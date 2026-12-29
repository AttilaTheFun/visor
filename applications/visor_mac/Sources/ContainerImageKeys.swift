// The key of the containers' image's registry, on this Mac: typed once in
// Settings, straight into the server's keychain service over no API, so no
// other device can send or read one. Kept by the registry's name: another
// registry is never sent it.

import Foundation
import VisorContainerCore
import VisorProtocol
import VisorServer
import VisorServerApple

enum ContainerImageKeys {
    /// Whether one is kept for `registry`; nil when the keychain didn't say.
    static func isKept(_ registry: String) -> Bool? {
        switch secrets.lookup(ContainerSettings.imageKeyName(registry: registry)) {
        case .found: true
        case .absent: false
        case .unreadable: nil
        }
    }

    /// `typed` kept as the key of `registry`; why not, or nil.
    static func keep(_ typed: String, for registry: String) -> String? {
        let value = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 16 << 10, !value.contains(where: \.isWhitespace) else { return "That isn't a key: it's one word." }
        let name = ContainerSettings.imageKeyName(registry: registry)
        secrets.set(name, value)
        guard case .found(let kept) = secrets.lookup(name), kept == value else { return "The keychain didn't keep the key." }
        return nil
    }

    static func forget(_ registry: String) {
        secrets.set(ContainerSettings.imageKeyName(registry: registry), nil)
    }

    /// How `image`'s registry is reached; nil for a public one this Mac trusts.
    static func access(_ image: ContainerImageSetting?) throws -> ImageAccess? {
        guard let image, let address = ContainerImageAddress(image.address) else { return nil }
        let authority = image.authority.isEmpty ? nil : image.authority
        guard !image.user.isEmpty else { return authority.map { ImageAccess(user: "", key: "", authority: $0) } }
        switch secrets.lookup(ContainerSettings.imageKeyName(registry: address.registry)) {
        case .found(let key): return ImageAccess(user: image.user, key: key, authority: authority)
        case .absent: return ImageAccess(user: "", key: "", authority: authority)
        case .unreadable: throw ContainerAssetsError.registryKeyUnreadable(registry: address.registry)
        }
    }

    private static var secrets: KeychainSecrets { KeychainSecrets(service: MacPlaces.serverService) }
}

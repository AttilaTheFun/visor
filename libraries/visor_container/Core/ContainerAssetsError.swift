// Why the container's assets couldn't be had, for a person.

import Foundation

public enum ContainerAssetsError: Error, Equatable, Sendable, LocalizedError, CustomStringConvertible {
    /// The Visor volume isn't mounted where Visor looks.
    case noVisorVolume(String)
    /// A download's SHA-256 wasn't the one pinned.
    case checksumMismatch(what: String, expected: String, found: String)
    /// The kernel isn't in its archive at the path pinned.
    case memberMissing(String)
    /// An image pulled isn't of the digest pinned.
    case digestMismatch(what: String, expected: String, found: [String])
    /// No image digest: no container.json in the app and none in Settings.
    case noImagePinned
    /// The registry didn't take the user name and key (or their lack).
    case registryRefused(registry: String, hadKey: Bool)
    /// The registry wasn't reached, or not as the one it should be (why).
    case registryNotReached(registry: String, ownAuthority: Bool, why: String)
    /// The registry has a key, and Visor was started with a proxy to reach it through.
    case registryKeyThroughProxy(registry: String)
    /// The keychain didn't tell of the registry's key.
    case registryKeyUnreadable(registry: String)
    /// The certificate authority given isn't a certificate.
    case badAuthority
    /// Visor's Linux programs folder has an entry the link rule refuses.
    case toolRefused(name: String, reason: String)
    /// Visor's Linux programs folder lacks one the container needs.
    case toolMissing(String)
    /// A Visor version that can't name a folder.
    case invalidVersion(String)

    public var description: String {
        switch self {
        case let .noVisorVolume(path):
            "There's no Visor volume at \(path). Make it with Visor Disk Utility, then try again."
        case let .checksumMismatch(what, expected, found):
            "\(what) isn't the one pinned: its SHA-256 is \(found), not \(expected)."
        case let .memberMissing(member):
            "The kernel's archive has no \(member)."
        case let .digestMismatch(what, expected, found):
            "\(what) isn't the image pinned: \(expected) is not among \(found.joined(separator: ", "))."
        case .noImagePinned:
            "No agent image is pinned: this Visor has no container.json, and Settings names no image digest."
        case let .registryRefused(registry, hadKey):
            hadKey ? "\(registry) refused the image's user name and key. Check them in Settings."
                : "\(registry) wants a user name and key for the image. Add them in Settings."
        case let .registryNotReached(registry, ownAuthority, why):
            "\(registry) can't be reached, or its certificate isn't from "
                + (ownAuthority ? "the certificate authority given in Settings" : "an authority this Mac trusts") + " (\(why))."
        case let .registryKeyThroughProxy(registry):
            "\(registry) has a key, which Visor sends to the registry itself, never through a proxy: Visor was started with HTTPS_PROXY set. "
                + "Start Visor without it, or with the registry in NO_PROXY."
        case let .registryKeyUnreadable(registry):
            "The keychain couldn't be read for \(registry)'s key. Start the container again once this Mac is unlocked."
        case .badAuthority:
            "The image's certificate authority isn't a certificate that can be read. Paste it again in Settings."
        case let .toolRefused(name, reason):
            "Visor's Linux program \(name) is refused: \(reason)."
        case let .toolMissing(name):
            "Visor's Linux programs have no \(name)."
        case let .invalidVersion(version):
            "\"\(version)\" can't name a folder of Visor's Linux programs."
        }
    }

    public var errorDescription: String? { description }
}

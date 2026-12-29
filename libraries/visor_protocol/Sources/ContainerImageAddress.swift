/// A container image's address, as Settings takes one: a registry, a name
/// and a digest (`registry.example/team/image@sha256:…`). Never a tag, which
/// can move, and always with its registry, which is where its key goes.
public struct ContainerImageAddress: Hashable, Sendable {
    /// `registry.example:5000`: the registry, with its port where given.
    public let registry: String
    /// `registry.example:5000/team/image`.
    public let repository: String
    /// `sha256:<64 hex>`.
    public let digest: String

    public var text: String { repository + "@" + digest }

    /// Nil for anything else; `refusal(_:)` says why.
    public init?(_ text: String) {
        guard Self.refusal(text) == nil else { return nil }
        let parts = text.split(separator: "@", maxSplits: 1)
        repository = String(parts[0])
        digest = String(parts[1])
        registry = String(repository.prefix { $0 != "/" })
    }

    /// Why `text` isn't an image's address; nil when it is.
    public static func refusal(_ text: String) -> String? {
        if text.contains("://") { return "Leave out “https://”: an image's address begins with its registry's name." }
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return "An image's address ends with its digest, “@sha256:…”: a tag can move." }
        let hex = parts[1].dropFirst("sha256:".count)
        guard parts[1].hasPrefix("sha256:"), hex.count == 64, hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            return "The digest is “sha256:” and 64 digits (0–9, a–f)."
        }
        let names = parts[0].split(separator: "/", omittingEmptySubsequences: false)
        guard names.count >= 2, isRegistry(names[0]) else {
            return "An image's address begins with its registry, such as “registry.example/team/image@sha256:…”."
        }
        guard names.dropFirst().allSatisfy(isName) else {
            return "The image's name is lowercase letters, digits, dots, dashes and underscores, with no tag."
        }
        return nil
    }

    /// `localhost`, a name with a dot, or either with a port.
    private static func isRegistry(_ text: Substring) -> Bool {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2, let host = parts.first, let first = host.first, let last = host.last else { return false }
        if parts.count == 2 { guard let port = Int(parts[1]), (1...65535).contains(port), String(port) == parts[1] else { return false } }
        guard host == "localhost" || host.contains("."), first.isLetter || first.isNumber, last.isLetter || last.isNumber else { return false }
        return host.allSatisfy { isLowercase($0) || $0 == "." || $0 == "-" }
    }

    private static func isName(_ text: Substring) -> Bool {
        guard let first = text.first, let last = text.last, isLowercase(first), isLowercase(last) else { return false }
        return text.allSatisfy { isLowercase($0) || $0 == "." || $0 == "-" || $0 == "_" }
    }

    private static func isLowercase(_ character: Character) -> Bool {
        ("a"..."z").contains(character) || ("0"..."9").contains(character)
    }
}

import Foundation

/// The containers' image as Settings has it, in place of the release's. The
/// registry's key isn't here: it's in the server's keychain, typed there.
public struct ContainerImageSetting: Codable, Equatable, Sendable {
    /// The image (ContainerImageAddress); empty for the release's.
    public var address: String
    /// The user name its registry takes the key with; empty for a public image.
    public var user: String
    /// The one certificate authority its registry's certificate must come
    /// from (PEM); empty for those this Mac trusts.
    public var authority: String

    public init(address: String = "", user: String = "", authority: String = "") {
        self.address = address
        self.user = user
        self.authority = authority
    }

    /// The setting with nothing around its words.
    public var trimmed: ContainerImageSetting {
        ContainerImageSetting(address: Self.trim(address), user: Self.trim(user), authority: Self.trim(authority))
    }

    /// Why it can't be set; nil when it can.
    public var refusal: String? {
        if address.isEmpty { return user.isEmpty && authority.isEmpty ? nil : "Give the image's address too." }
        if let refusal = ContainerImageAddress.refusal(address) { return refusal }
        guard user.utf8.count <= 256, user.allSatisfy({ !$0.isWhitespace && $0 != ":" }) else { return "The user name is one word, without a colon." }
        guard !authority.isEmpty else { return nil }
        if authority.contains("PRIVATE KEY") { return "That's a private key. Paste the authority's certificate alone." }
        guard authority.utf8.count <= 16 << 10, authority.hasPrefix(Self.begin), authority.hasSuffix(Self.end),
              authority.components(separatedBy: Self.begin).count == 2 else {
            return "The certificate authority is one certificate in PEM, from “\(Self.begin)” to “\(Self.end)”."
        }
        return nil
    }

    private static let begin = "-----BEGIN CERTIFICATE-----"
    private static let end = "-----END CERTIFICATE-----"

    private static func trim(_ text: String) -> String {
        guard let first = text.firstIndex(where: { !$0.isWhitespace }), let last = text.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(text[first...last])
    }

    public var json: JSONValue { .object(["address": .string(address), "user": .string(user), "authority": .string(authority)]) }

    /// `null` is the release's image; nil for what's neither.
    public init?(json: JSONValue) {
        if case .null = json { self.init(); return }
        guard let fields = json.object, let address = fields["address"]?.string else { return nil }
        self.init(address: address, user: fields["user"]?.string ?? "", authority: fields["authority"]?.string ?? "")
    }
}

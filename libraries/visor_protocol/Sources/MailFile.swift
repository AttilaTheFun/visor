/// The file a message came with (docs/agent-mail.md, "A file with a
/// message"): what it is, and until when Visor keeps its copy for the
/// recipient. What it was stays with the message once the copy is gone, so
/// that it can be asked for again.
public struct MailFile: Codable, Hashable, Sendable {
    /// Its name, of plain characters alone.
    public var name: String
    /// In bytes.
    public var size: Int
    /// In lower-case hexadecimal.
    public var sha256: String
    /// Until when the copy is kept, in seconds since 1970.
    public var expires: Double
    /// When the recipient took it, in seconds since 1970: the copy went then.
    public var taken: Double?

    public init(name: String, size: Int, sha256: String, expires: Double, taken: Double? = nil) {
        self.name = name
        self.size = size
        self.sha256 = sha256
        self.expires = expires
        self.taken = taken
    }

    /// Whether Visor still keeps the copy for its recipient.
    public func waits(at now: Double) -> Bool { taken == nil && expires > now }
}

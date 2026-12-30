/// A box in a container: whose it is, and whether it runs.
public struct ContainerBox: Equatable, Sendable {
    /// The session that made it.
    public var session: String
    /// The name its agent gave it.
    public var name: String
    public var running: Bool
    /// What its files take, where that was measured.
    public var bytes: Double?

    public init(session: String, name: String, running: Bool, bytes: Double? = nil) {
        self.session = session
        self.name = name
        self.running = running
        self.bytes = bytes
    }

    /// Its folder's name. A session's id has no way to end where another's
    /// begins: the name an agent gives never comes first.
    public var folder: String { Self.folder(session: session, name: name) }

    public static func folder(session: String, name: String) -> String { session + "-" + name }

    /// A name an agent may give: 1 to 40 of a-z, 0-9 and -.
    public static func isName(_ text: String) -> Bool { (1...40).contains(text.utf8.count) && isPlain(text) }

    /// A session's id as a box can be named by.
    public static func isSession(_ text: String) -> Bool { (8...36).contains(text.utf8.count) && isPlain(text) && !text.hasPrefix("-") }

    private static func isPlain(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }
}

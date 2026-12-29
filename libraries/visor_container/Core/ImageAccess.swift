// How an image's registry is reached, where it isn't a public one: the user
// name and key it takes, and the one authority its certificate must come
// from. Never printed: its description says only what's there.

public struct ImageAccess: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let user: String
    public let key: String
    /// PEM; nil for the authorities this Mac trusts.
    public let authority: String?

    public init(user: String, key: String, authority: String?) {
        self.user = user
        self.key = key
        self.authority = authority
    }

    public var description: String { "ImageAccess(\(key.isEmpty ? "no key" : "a key"), \(authority == nil ? "this Mac's authorities" : "its own authority"))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

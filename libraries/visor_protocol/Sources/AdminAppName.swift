/// An app of the computer's as an admin agent's mac_app lists it: its name,
/// and whether the owner lets it be reopened.
public struct AdminAppName: Equatable, Sendable {
    /// What the owner lets `reopen` do with an app.
    public enum Reopen: Equatable, Sendable {
        /// Nothing: it may be shown alone.
        case never
        /// Open it while it isn't running; it's never asked to quit.
        case ifNotRunning
        /// Ask it to quit if it runs, then open it.
        case always
    }

    public let name: String
    public let reopen: Reopen

    public init(_ name: String, reopen: Reopen = .never) {
        self.name = name
        self.reopen = reopen
    }
}

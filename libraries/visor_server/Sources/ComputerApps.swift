/// The apps on this computer, for an admin session's mac_app: seen, opened
/// and asked to quit, never ended by force or changed. Given by the binary
/// that can (Visor.app); without it there's no such tool.
public protocol ComputerApps: Sendable {
    /// The app `bundle` as it is now, and its background agent (`agent`,
    /// a launchd label) if it has one.
    func state(of bundle: String, agent: String?) async -> ComputerAppState
    /// Opened, without coming to the front: why not, or nil.
    func open(_ bundle: String) async -> String?
    /// Asked to quit, as its own Quit does, its background agent left
    /// alone: whether the ask was taken.
    func quit(_ bundle: String, agent: String?) async -> Bool
    /// The newest version `repository` has published on GitHub.
    func published(_ repository: String) async throws -> String
}

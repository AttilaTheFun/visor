import Foundation

/// An app on this computer, as it is now (ComputerApps).
public struct ComputerAppState: Equatable, Sendable {
    /// The installed version; nil: it isn't installed.
    public var version: String?
    public var running: Bool
    /// Since when it runs, where the system says.
    public var since: Date?
    /// Whether its background agent runs; nil: it has none, or the system
    /// didn't say.
    public var agentRunning: Bool?

    public init(version: String?, running: Bool, since: Date? = nil, agentRunning: Bool? = nil) {
        self.version = version
        self.running = running
        self.since = since
        self.agentRunning = agentRunning
    }
}

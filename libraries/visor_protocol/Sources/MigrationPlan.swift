/// What the server a session moves to will do (`POST /api/migration/plan`):
/// where the session runs there — a new, empty folder of that server's
/// choosing — and whether its agent is installed.
public struct MigrationPlan: Codable, Equatable, Sendable {
    /// Names the move there, for the files written to it and its end.
    public var id: String
    public var cwd: String
    /// Whether the agent's tool is installed there.
    public var agentInstalled: Bool
    /// The offered session's route, said back: a server from before routes
    /// says none, and would start the session as its plain agent.
    public var route: AgentRoute?

    public init(id: String, cwd: String, agentInstalled: Bool, route: AgentRoute? = nil) {
        self.id = id
        self.cwd = cwd
        self.agentInstalled = agentInstalled
        self.route = route
    }

    /// Why `session` can't move by this plan to `computer`, or nil.
    public func refusal(of session: SessionInfo, to computer: String) -> String? {
        guard session.route != route else { return nil }
        return "\(computer) needs a newer Visor to take this session: the one there would start it as \(session.agent.title), not \(session.agentTitle)."
    }
}

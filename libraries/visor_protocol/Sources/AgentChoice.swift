/// What a new session is started with: an agent as itself, or by a route
/// ("Claude Code", "Ori Claude").
public struct AgentChoice: Hashable, Sendable {
    public let agent: AgentKind
    public let route: AgentRoute?

    public init(_ agent: AgentKind, by route: AgentRoute? = nil) {
        self.agent = agent
        self.route = route
    }

    public var title: String { route?.title(of: agent) ?? agent.title }

    /// Its name among `others`: "Claude" for Claude Code beside "Ori Claude".
    public func title(among others: [AgentChoice]) -> String {
        route == nil && agent == .claude && others.contains { $0.agent == agent && $0.route != nil } ? "Claude" : title
    }
}

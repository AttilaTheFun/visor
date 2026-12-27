/// Another way an agent is started: the same program and conversations,
/// with its models and its bill elsewhere. A session keeps the one it was
/// started with. Its agent stays Claude Code or Codex, so a client that
/// knows no routes shows it as that.
public struct AgentRoute: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    /// OpenRouter's Ori: `ori claude`, `ori codex`.
    public static let ori = AgentRoute(rawValue: "ori")

    /// The routes this build starts agents by. One of a later build's still
    /// names its session, and starts nothing here.
    public static let known: [AgentRoute] = [.ori]

    /// "Ori Claude", "Ori Codex".
    public func title(of agent: AgentKind) -> String {
        rawValue.prefix(1).uppercased() + rawValue.dropFirst() + " " + (agent == .claude ? "Claude" : agent.title)
    }

    /// agent_protocol's name for `agent`'s harness started this way.
    public func harness(of agent: AgentKind) -> String { rawValue + "-" + agent.rawValue }

    /// Whose harness `name` is, and by which route: "ori-codex" is Codex's,
    /// by Ori; "claude" Claude's, by none. A name that isn't an agent's (a
    /// test's) is Claude's.
    public static func family(of name: String) -> (agent: AgentKind, route: AgentRoute?) {
        for route in known {
            for agent in AgentKind.allCases where name == route.harness(of: agent) { return (agent, route) }
        }
        return (AgentKind.allCases.first { $0.rawValue == name } ?? .claude, nil)
    }

    // One word on the wire and in the store, as a kind is.
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// What a session runs: a command-line agent, chatted with.
public enum AgentKind: String, Codable, CaseIterable, Sendable {
    case claude
    case codex
    /// Google's Antigravity (`agy`), in the Sessions container alone.
    case antigravity
    /// A session kept under an agent Visor no longer offers ("openrouter",
    /// or any other name it does not know): it still opens, with what it
    /// said, but nothing can start it.
    case unavailable

    /// The agents a session can be started with.
    public static var allCases: [AgentKind] { [.claude, .codex, .antigravity] }

    public var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .unavailable: "Agent no longer available"
        }
    }

    /// Whether a session of this kind can run at all.
    public var startable: Bool { self != .unavailable }

    /// A kind as named on the wire or in a store. A name no longer
    /// offered reads as Claude ("ori", a Claude-protocol harness), or as
    /// unavailable ("openrouter", whose harness Visor dropped), so what was
    /// kept under it still opens. Any other name is none: a list read off
    /// the wire leaves out what it names ("shell", the terminal sessions of
    /// a server of 0.31 or before).
    public init?(wire: String) {
        switch wire {
        case "ori": self = .claude
        case "openrouter": self = .unavailable
        default: self.init(rawValue: wire)
        }
    }

    /// A stored kind: one this build does not know is unavailable, never
    /// a failure to read the store, and never another agent started on a
    /// conversation that was not its own.
    public init(from decoder: Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        self = AgentKind(wire: name) ?? .unavailable
    }

    /// The command-line tool.
    public var tool: String { self == .antigravity ? "agy" : rawValue }

    /// Whether it runs on a computer itself, not only in its container.
    public var runsNatively: Bool { self == .claude || self == .codex }
}

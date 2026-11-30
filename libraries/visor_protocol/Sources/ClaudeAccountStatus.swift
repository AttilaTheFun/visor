// One of the Sessions container's Claude accounts as `GET /api/container`
// says (docs/containers.md, "Claude's credential"): its name, whether it's
// the active one (preferred) and the one agent-proxy used last, and how it
// stands: ok, at its limit until a time, or failing (Anthropic refused it as
// a credential lately). Never its token.

public struct ClaudeAccountStatus: Equatable, Sendable, Identifiable {
    /// How it stands.
    public enum State: String, Sendable {
        case ok, limited, failing
    }

    public var name: String
    /// The one preferred: used while it isn't at its limit.
    public var active: Bool
    /// The one agent-proxy sent the latest request with.
    public var inUse: Bool
    public var state: State
    /// Until when it's at its limit or passed over, in seconds since 1970.
    public var until: Double?

    public var id: String { name }

    public init(name: String, active: Bool = false, inUse: Bool = false, state: State = .ok, until: Double? = nil) {
        self.name = name
        self.active = active
        self.inUse = inUse
        self.state = state
        self.until = until
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["name": .string(name), "active": .bool(active), "inUse": .bool(inUse), "state": .string(state.rawValue)]
        if let until { o["until"] = .number(until) }
        return .object(o)
    }

    /// Nil for what isn't one (no name).
    public init?(json: JSONValue) {
        guard let name = json["name"].string else { return nil }
        self.init(name: name, active: json["active"].bool ?? false, inUse: json["inUse"].bool ?? false,
                  state: json["state"].string.flatMap(State.init(rawValue:)) ?? .ok, until: json["until"].double)
    }
}

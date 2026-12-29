// What a check of an MCP entry's server found
// (`POST /api/agent-proxy/entries/<name>/check`).

public enum AgentProxyEntryCheck: Equatable, Sendable {
    /// It answers, and gives agents this many tools.
    case answers(tools: Int)
    /// It can't be used now, and why, for a person.
    case fails(String)

    /// As the API's JSON says it; nil for anything else.
    public init?(json: JSONValue) {
        guard let answers = json["answers"].bool else { return nil }
        self = answers ? .answers(tools: json["tools"].int ?? 0) : .fails(json["problem"].string ?? "It can't be used now.")
    }

    /// For a person.
    public var words: String {
        switch self {
        case .answers(let tools): "It answers, with \(tools) tool\(tools == 1 ? "" : "s")."
        case .fails(let why): why
        }
    }
}

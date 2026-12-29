// One of agent-proxy's entries as the settings API says it
// (`GET /api/agent-proxy/entries`): its URL, its auth header and token's
// name with whether the token is kept (never its value), whether it's an MCP
// server the agents are told of, and which containers it's for.

public struct AgentProxyEntryInfo: Equatable, Sendable, Identifiable {
    public var name: String
    public var url: String
    public var header: String?
    public var token: String?
    public var prefix: String?
    public var sessionHeader: String?
    public var tokenKept: Bool
    public var mcp: Bool
    public var containers: [String]
    /// Reads alone (GET and HEAD) go to its host.
    public var readOnly = false
    /// The sessions whose running agents started before it was there and so
    /// don't have it: the idle ones, and those at work.
    public var idleWithout = 0
    public var workingWithout = 0

    public var id: String { name }

    public init(name: String, url: String, header: String? = nil, token: String? = nil, prefix: String? = nil, sessionHeader: String? = nil,
                tokenKept: Bool = false, mcp: Bool = false, containers: [String] = ["sessions", "admin"]) {
        self.name = name
        self.url = url
        self.header = header
        self.token = token
        self.prefix = prefix
        self.sessionHeader = sessionHeader
        self.tokenKept = tokenKept
        self.mcp = mcp
        self.containers = containers
    }

    /// As the API's JSON says it; nil without a name and url.
    public init?(json: JSONValue) {
        guard let name = json["name"].string, let url = json["url"].string else { return nil }
        let auth = json["auth"]
        self.init(name: name, url: url, header: auth["header"].string, token: auth["token"].string, prefix: auth["prefix"].string,
                  sessionHeader: auth["sessionHeader"].string, tokenKept: json["tokenKept"].bool ?? false, mcp: json["mcp"].bool ?? false,
                  containers: (json["containers"].array ?? []).compactMap(\.string))
        readOnly = json["readOnly"].bool ?? false
        idleWithout = json["without"]["idle"].int ?? 0
        workingWithout = json["without"]["working"].int ?? 0
    }
}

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
    /// The paths those may be under; none: its url's.
    public var paths: [String] = []
    /// Where containers reach one that's on the server's computer itself.
    public var guestURL: String?
    /// The sessions whose running agents started before it was there and so
    /// don't have it: the idle ones, and those at work.
    public var idleWithout = 0
    public var workingWithout = 0

    /// The sessions an MCP server is for, by id; nil: every one of its places.
    public var sessions: [String]?
    /// Added by an admin session: its calls never reach the server's computer
    /// itself, until the owner lets them.
    public var elsewhereOnly = false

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

    /// What a read-only one opens, plainly, for Settings; nil for another.
    public var opens: String? {
        guard readOnly else { return nil }
        let who = switch (containers.contains("sessions"), containers.contains("admin")) {
        case (true, true): "Agents in both containers"
        case (false, true): "Agents in the admin container"
        default: "Agents in the Sessions container"
        }
        let listed = paths.count > 1 ? paths.dropLast().joined(separator: ", ") + " and " + paths[paths.count - 1] : paths.first
        let what = listed.map { "\($0) at \(url)" } ?? url
        guard let guestURL else { return "\(who) may read \(what), and can't write there." }
        return "\(who) may read \(what), on this Mac itself, and can't write there. This opens nothing else on this Mac. They reach it as \(guestURL)."
    }

    /// As the API's JSON says it; nil without a name and url.
    public init?(json: JSONValue) {
        guard let name = json["name"].string, let url = json["url"].string else { return nil }
        let auth = json["auth"]
        self.init(name: name, url: url, header: auth["header"].string, token: auth["token"].string, prefix: auth["prefix"].string,
                  sessionHeader: auth["sessionHeader"].string, tokenKept: json["tokenKept"].bool ?? false, mcp: json["mcp"].bool ?? false,
                  containers: (json["containers"].array ?? []).compactMap(\.string))
        readOnly = json["readOnly"].bool ?? false
        paths = (json["paths"].array ?? []).compactMap(\.string)
        guestURL = json["guestURL"].string
        sessions = json["sessions"].array?.compactMap(\.string)
        elsewhereOnly = json["elsewhereOnly"].bool ?? false
        idleWithout = json["without"]["idle"].int ?? 0
        workingWithout = json["without"]["working"].int ?? 0
    }
}

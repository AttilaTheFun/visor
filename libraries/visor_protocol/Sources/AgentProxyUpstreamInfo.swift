// One of agent-proxy's MCP upstreams as the settings API says it
// (`GET /api/agent-proxy/upstreams`): where it forwards to, its plain
// headers, its secret headers by name with whether each value is kept
// (never the value), the tools withheld, and where containers reach it.

public struct AgentProxyUpstreamInfo: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var url: String
    public var headers: [String: String]
    public var secretHeaders: [String]
    public var withheldTools: [String]
    public var containerHost: String?
    /// Its secret headers whose values are kept.
    public var secretsKept: [String]

    public var id: String { name }

    public init(name: String, url: String, headers: [String: String] = [:], secretHeaders: [String] = [], withheldTools: [String] = [],
                containerHost: String? = nil, secretsKept: [String] = []) {
        self.name = name
        self.url = url
        self.headers = headers
        self.secretHeaders = secretHeaders
        self.withheldTools = withheldTools
        self.containerHost = containerHost
        self.secretsKept = secretsKept
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        url = try c.decode(String.self, forKey: .url)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        secretHeaders = try c.decodeIfPresent([String].self, forKey: .secretHeaders) ?? []
        withheldTools = try c.decodeIfPresent([String].self, forKey: .withheldTools) ?? []
        containerHost = try c.decodeIfPresent(String.self, forKey: .containerHost)
        secretsKept = try c.decodeIfPresent([String].self, forKey: .secretsKept) ?? []
    }

    /// As the API's JSON says it; nil without a name and url.
    public init?(json: JSONValue) {
        guard let name = json["name"].string, let url = json["url"].string else { return nil }
        var headers: [String: String] = [:]
        for (key, value) in json["headers"].object ?? [:] { if let text = value.string { headers[key] = text } }
        self.init(name: name, url: url, headers: headers, secretHeaders: (json["secretHeaders"].array ?? []).compactMap(\.string),
                  withheldTools: (json["withheldTools"].array ?? []).compactMap(\.string), containerHost: json["containerHost"].string,
                  secretsKept: (json["secretsKept"].array ?? []).compactMap(\.string))
    }
}

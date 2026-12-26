// Whether the admin container's GitHub acts as the computer's owner now
// (docs/containers.md, "GitHub as the owner"), as `GET /api/admin-sessions`
// says it under `github`: the account it acts as, or why it can't. Never the
// token, its length or its start.

/// The owner's GitHub for the admin container, as it stands.
public struct OwnerGitHubStanding: Codable, Hashable, Sendable {
    /// Whether the admin container's GitHub requests go on as the owner.
    public var acting: Bool
    /// The account they act as, once GitHub has said it.
    public var login: String?
    /// "present, scope ok", or why not ("no one is signed in to GitHub …").
    public var said: String
    /// The credential they go on with, by name ("shireworks", "personal
    /// token"); nil from a server that doesn't say (before 0.105).
    public var credential: String?
    /// The day that credential ends ("2027-03-01"), where it does.
    public var until: String?

    public init(acting: Bool, login: String? = nil, said: String, credential: String? = nil, until: String? = nil) {
        self.acting = acting
        self.login = login
        self.said = said
        self.credential = credential
        self.until = until
    }

    public var json: JSONValue {
        var object: [String: JSONValue] = ["acting": .bool(acting), "said": .string(said)]
        if let login { object["login"] = .string(login) }
        if let credential { object["credential"] = .string(credential) }
        if let until { object["until"] = .string(until) }
        return .object(object)
    }

    public init?(json: JSONValue) {
        guard let acting = json["acting"].bool, let said = json["said"].string else { return nil }
        self.init(acting: acting, login: json["login"].string, said: said,
                  credential: json["credential"].string, until: json["until"].string)
    }
}

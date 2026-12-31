// A session moved into the admin container (docs/containers.md, "Admin
// sessions"): by whom, when, and until when (a move back by itself after
// the hours its mover chose; none: until moved out). Moved in by the
// computer's owner from a signed-in client, by the admin token, or by an
// agent already in the admin container; moved out by any of them, by the
// session's own agent (release_admin), or by its time running out. Kept by
// the server, each step in its trail (AdminAuditEntry).

/// One placement, as the server keeps it and clients show it.
public struct AdminPlacement: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable {
        /// In the admin container (or being moved there).
        case inside
        /// Moved out, or its time ran out.
        case out
    }

    public var id: String
    /// The session, and its title when it was moved in.
    public var session: String
    public var title: String
    /// Who or what moved it in ("a signed-in client", "the admin token",
    /// "admin session <title>"), and when (seconds since 1970).
    public var movedBy: String
    public var at: Double
    /// When it's moved back by itself; nil: until moved out.
    public var until: Double?
    public var state: State
    /// When it was moved out, by whom, and why.
    public var ended: Double?
    public var endedBy: String?
    public var why: String?
    /// Whether its agent may administer Visor, by the owner's switch: true,
    /// or nil for off, as it is until the owner turns it on.
    public var mayAdminister: Bool?

    public init(id: String, session: String, title: String, movedBy: String, at: Double, until: Double? = nil, state: State = .inside) {
        self.id = id
        self.session = session
        self.title = title
        self.movedBy = movedBy
        self.at = at
        self.until = until
        self.state = state
    }

    /// In the admin container still.
    public var isActive: Bool { state == .inside }
}

extension AdminPlacement {
    public var json: JSONValue {
        var o: [String: JSONValue] = ["id": .string(id), "session": .string(session), "title": .string(title), "movedBy": .string(movedBy),
                                      "at": .number(at), "state": .string(state.rawValue)]
        if let until { o["until"] = .number(until) }
        if let ended { o["ended"] = .number(ended) }
        if let endedBy { o["endedBy"] = .string(endedBy) }
        if let why { o["why"] = .string(why) }
        if mayAdminister == true { o["mayAdminister"] = .bool(true) }
        return .object(o)
    }

    /// Nil for what isn't one.
    public init?(json: JSONValue) {
        guard let id = json["id"].string, let session = json["session"].string,
              let state = json["state"].string.flatMap(State.init(rawValue:)) else { return nil }
        self.init(id: id, session: session, title: json["title"].string ?? "", movedBy: json["movedBy"].string ?? "",
                  at: json["at"].double ?? 0, until: json["until"].double, state: state)
        ended = json["ended"].double
        endedBy = json["endedBy"].string
        why = json["why"].string
        mayAdminister = json["mayAdminister"].bool == true ? true : nil
    }
}

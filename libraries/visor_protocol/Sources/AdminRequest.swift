// A session's request for admin rights (docs/containers.md, "Admin
// sessions"): asked by its agent (Visor's request_admin tool), approved
// only by the computer's owner, and ended by a revoke, its expiry, or the
// session giving it up. While approved, the session is placed in the admin
// container, whose streams alone have the admin credentials attached. Each
// step is kept in the server's audit trail (AdminAuditEntry).

/// One request, as the server keeps it and clients show it.
public struct AdminRequest: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable {
        /// Asked, not yet answered.
        case pending
        /// Approved: the session is (or is being) placed in the admin container.
        case approved
        /// Refused by the owner.
        case denied
        /// Taken back before its time.
        case revoked
        /// Its time ran out.
        case expired
        /// Given up by its session (release_admin), or replaced by a newer
        /// request of its own.
        case withdrawn
    }

    public var id: String
    /// The session it's for, and its title when asked.
    public var session: String
    public var title: String
    /// Why its agent asks, in its words.
    public var reason: String
    /// How long it asks for, in minutes; nil: until revoked.
    public var minutes: Int?
    /// When it was asked (seconds since 1970).
    public var asked: Double
    public var state: State
    /// When it was approved or denied, and by whom (an approver's name, or
    /// what took it: "the admin token" can never approve).
    public var decided: Double?
    public var decidedBy: String?
    /// When an approval ends by itself; nil: until revoked.
    public var until: Double?
    /// When it ended (revoked, expired, withdrawn), by whom, and why.
    public var ended: Double?
    public var endedBy: String?
    public var why: String?

    public init(id: String, session: String, title: String, reason: String, minutes: Int?, asked: Double, state: State = .pending) {
        self.id = id
        self.session = session
        self.title = title
        self.reason = reason
        self.minutes = minutes
        self.asked = asked
        self.state = state
    }

    /// Pending or approved: what a session has at most one of.
    public var isActive: Bool { state == .pending || state == .approved }
}

/// One step in the admin trail: a request, an answer, a move in or out, an
/// end. Never removed by Visor.
public struct AdminAuditEntry: Codable, Hashable, Sendable {
    public enum Event: String, Codable, Hashable, Sendable {
        case requested, approved, denied, revoked, expired, withdrawn
        /// The session placed in the admin container, or taken out of it.
        case movedIn, movedOut
        /// A write the admin container made to GitHub as the owner: its
        /// `detail` says what (never a header, a body or the token), its
        /// `title` the sessions placed there then.
        case githubWrite
    }

    /// When (seconds since 1970).
    public var at: Double
    public var event: Event
    public var request: String
    public var session: String
    public var title: String
    /// Who or what did it: an approver, "its agent", "expiry", "the admin token", ….
    public var by: String
    /// More: the reason asked, the time approved until, where it moved.
    public var detail: String

    public init(at: Double, event: Event, request: String, session: String, title: String, by: String, detail: String = "") {
        self.at = at
        self.event = event
        self.request = request
        self.session = session
        self.title = title
        self.by = by
        self.detail = detail
    }
}

extension AdminRequest {
    public var json: JSONValue {
        var o: [String: JSONValue] = ["id": .string(id), "session": .string(session), "title": .string(title), "reason": .string(reason),
                                      "asked": .number(asked), "state": .string(state.rawValue)]
        if let minutes { o["minutes"] = .number(Double(minutes)) }
        if let decided { o["decided"] = .number(decided) }
        if let decidedBy { o["decidedBy"] = .string(decidedBy) }
        if let until { o["until"] = .number(until) }
        if let ended { o["ended"] = .number(ended) }
        if let endedBy { o["endedBy"] = .string(endedBy) }
        if let why { o["why"] = .string(why) }
        return .object(o)
    }

    /// Nil for what isn't one.
    public init?(json: JSONValue) {
        guard let id = json["id"].string, let session = json["session"].string,
              let state = json["state"].string.flatMap(State.init(rawValue:)) else { return nil }
        self.init(id: id, session: session, title: json["title"].string ?? "", reason: json["reason"].string ?? "",
                  minutes: json["minutes"].int, asked: json["asked"].double ?? 0, state: state)
        decided = json["decided"].double
        decidedBy = json["decidedBy"].string
        until = json["until"].double
        ended = json["ended"].double
        endedBy = json["endedBy"].string
        why = json["why"].string
    }
}

extension AdminAuditEntry {
    public var json: JSONValue {
        .object(["at": .number(at), "event": .string(event.rawValue), "request": .string(request), "session": .string(session),
                 "title": .string(title), "by": .string(by), "detail": .string(detail)])
    }

    public init?(json: JSONValue) {
        guard let event = json["event"].string.flatMap(Event.init(rawValue:)), let request = json["request"].string else { return nil }
        self.init(at: json["at"].double ?? 0, event: event, request: request, session: json["session"].string ?? "",
                  title: json["title"].string ?? "", by: json["by"].string ?? "", detail: json["detail"].string ?? "")
    }
}

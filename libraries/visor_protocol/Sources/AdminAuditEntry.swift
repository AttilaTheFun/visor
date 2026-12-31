// The admin trail (docs/containers.md, "Admin sessions"): each move of a
// session into or out of the admin container, and each placement whose time
// ran out (AdminPlacement), with who or what did it. 0.79's events
// (requested, approved, denied, revoked, withdrawn) are read still.

/// One step in the admin trail: a move in or out, or a time run out. Never
/// removed by Visor.
public struct AdminAuditEntry: Codable, Hashable, Sendable {
    public enum Event: String, Codable, Hashable, Sendable {
        case requested, approved, denied, revoked, expired, withdrawn
        /// The session placed in the admin container, or taken out of it.
        case movedIn, movedOut
        /// A write the admin container made to GitHub as the owner: its
        /// `detail` says what (never a header, a body or the token), its
        /// `title` the sessions placed there then.
        case githubWrite
        /// A tool call the admin container's agent made to Nimbus with the
        /// admin key: its `session` the one whose token made it (exact), its
        /// `detail` the tools and the status, never their arguments.
        case nimbusCall
        /// A tool call an admin session made to an MCP server that is for the
        /// admin container alone: its `detail` the server, the tools and what
        /// came of it, never what was sent or answered.
        case toolCall
        /// An app of the computer's an admin session reopened, or was
        /// refused (mac_app): its `detail` says what came of it.
        case macApp
        /// The owner's switch that lets a session administer Visor, turned
        /// on or off: its `detail` says which.
        case administers
        /// What such a session did to Visor's other sessions, or was
        /// refused: its `detail` the tool and what came of it.
        case visorTool
        /// A file sent with a message to or by a session placed there, or
        /// taken by one: its `detail` both sessions, the file's name, size
        /// and SHA-256, never what is in it.
        case file
    }

    /// When (seconds since 1970).
    public var at: Double
    public var event: Event
    public var request: String
    public var session: String
    public var title: String
    /// Who or what did it: "a signed-in client", "the admin token", "its own agent", ….
    public var by: String
    /// More: until when it was moved in, where it moved out to.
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

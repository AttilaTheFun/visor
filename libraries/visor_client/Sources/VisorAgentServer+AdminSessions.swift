// A server's admin sessions (docs/containers.md, "Admin sessions"): the
// sessions in its admin container and its trail (`GET
// /api/admin-sessions`), each an admin's call. The moves are the sessions'
// own (SessionAction.moveIntoAdmin, .moveOutOfAdmin).

import VisorProtocol
import VisorServices

/// What `GET /api/admin-sessions` answers.
public struct AdminSessions: Equatable, Sendable {
    public var placements: [AdminPlacement]
    public var audit: [AdminAuditEntry]
    /// Who the admin container's GitHub acts as, or why it can't; nil from
    /// a server that doesn't say (before 0.80, or not a Mac).
    public var github: OwnerGitHubStanding?
    /// Whether the admin container's Nimbus calls carry the admin key, or
    /// why not; nil from a server that doesn't say (no admin container).
    public var nimbus: OwnerGitHubStanding?

    public init(placements: [AdminPlacement] = [], audit: [AdminAuditEntry] = [], github: OwnerGitHubStanding? = nil,
                nimbus: OwnerGitHubStanding? = nil) {
        self.placements = placements
        self.audit = audit
        self.github = github
        self.nimbus = nimbus
    }

    public init?(json: JSONValue) {
        guard let placements = json["placements"].array else { return nil }
        self.init(placements: placements.compactMap(AdminPlacement.init(json:)),
                  audit: (json["audit"].array ?? []).compactMap(AdminAuditEntry.init(json:)),
                  github: OwnerGitHubStanding(json: json["github"]), nimbus: OwnerGitHubStanding(json: json["nimbus"]))
    }

    /// The admin container's writes to GitHub as the owner, latest first.
    public var githubWrites: [AdminAuditEntry] { audit.filter { $0.event == .githubWrite }.reversed() }

    /// The admin container's tool calls to Nimbus with the admin key, latest first.
    public var nimbusCalls: [AdminAuditEntry] { audit.filter { $0.event == .nimbusCall }.reversed() }

    /// The admin container's tool calls to servers that are for it alone, latest first.
    public var toolCalls: [AdminAuditEntry] { audit.filter { $0.event == .toolCall }.reversed() }
}

extension VisorAgentServer {
    public func adminSessions() async throws -> AdminSessions {
        let text = try await adminCall("GET", "/admin-sessions", body: "")
        guard let json = parseJSON(text), let sessions = AdminSessions(json: json) else {
            throw AgentServerError.message(Self.said(text) ?? "The server said nothing of its admin sessions")
        }
        return sessions
    }

    /// The owner's switch (0.117 and later); refused, in the server's words.
    public func setMayAdminister(_ session: String, _ on: Bool) async throws {
        _ = try await adminCall("POST", "/sessions/\(session)/mayAdminister", body: JSONValue.object(["on": .bool(on)]).encoded())
    }

    /// How its admin container stands, or nil from a server that doesn't
    /// say (before 0.79, or not reached).
    public func adminContainer() async -> ContainerStatus? {
        try? await containerStatus(admin: true)
    }

    /// A move into or out of the admin container: the sessions it answers
    /// with (none for a move out, which says its placement), or the
    /// server's refusal in its words.
    func adminMove(_ path: String, body: String) async throws -> Envelope {
        let text = try await adminCall("POST", path, body: body)
        return Envelope.decode(text, defaultType: "reply") ?? Envelope(type: "reply")
    }

    private func adminCall(_ method: String, _ path: String, body: String) async throws -> String {
        do {
            return try await callText(method, path, body: body)
        } catch {
            if let answer = VisorHost.http?.body(of: error) {
                if answer.contains("not found") { throw AgentServerError.unsupported }
                if let said = Self.said(answer) { throw AgentServerError.message(said) }
            }
            throw error
        }
    }
}

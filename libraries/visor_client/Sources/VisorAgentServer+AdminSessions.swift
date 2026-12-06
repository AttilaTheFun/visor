// A server's admin sessions (docs/containers.md, "Admin sessions"): its
// requests and their trail (`GET /api/admin-sessions`), and a request
// revoked or denied (`POST /api/admin-sessions/<id>/revoke|deny {text:
// why}`), each an admin's call. Approving is the owner's alone, by an
// approver's key: not here yet.

import VisorProtocol
import VisorServices

/// What `GET /api/admin-sessions` answers.
public struct AdminSessions: Equatable, Sendable {
    public var requests: [AdminRequest]
    public var audit: [AdminAuditEntry]

    public init(requests: [AdminRequest] = [], audit: [AdminAuditEntry] = []) {
        self.requests = requests
        self.audit = audit
    }

    public init?(json: JSONValue) {
        guard let requests = json["requests"].array else { return nil }
        self.init(requests: requests.compactMap(AdminRequest.init(json:)), audit: (json["audit"].array ?? []).compactMap(AdminAuditEntry.init(json:)))
    }
}

extension VisorAgentServer {
    public func adminSessions() async throws -> AdminSessions {
        let text = try await adminCall("GET", "/admin-sessions", body: "")
        guard let json = parseJSON(text), let sessions = AdminSessions(json: json) else {
            throw AgentServerError.message(Self.said(text) ?? "The server said nothing of its admin sessions")
        }
        return sessions
    }

    public func endAdminRequest(_ id: String, deny: Bool, why: String?) async throws -> AdminRequest {
        var body = Envelope(type: "admin")
        body.text = why
        let text = try await adminCall("POST", "/admin-sessions/\(id)/\(deny ? "deny" : "revoke")", body: body.encoded())
        guard let json = parseJSON(text), let request = AdminRequest(json: json) else {
            throw AgentServerError.message(Self.said(text) ?? "The server didn't say how the request stands")
        }
        return request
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

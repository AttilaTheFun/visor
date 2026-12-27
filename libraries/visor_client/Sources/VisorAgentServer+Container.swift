// The Sessions container of a server, as Settings shows it
// (docs/containers.md): `GET /api/container`, and Start and Stop
// (`POST /api/container/start`, `/stop`), each an admin's call; and as
// Migrate… asks of it, whether it takes sessions now; New Session's
// session started in it (`POST /api/container/sessions`); and the Claude
// credentials its agents reach Anthropic with, each named, set and removed
// (`POST` and `DELETE /api/container/claude`), never read back, and which
// is active (`POST /api/container/claude/settings`).

import VisorProtocol
import VisorServices

extension VisorAgentServer {
    /// How it stands (`admin`: the admin container, `/api/container/admin`).
    public func containerStatus(admin: Bool = false) async throws -> ContainerStatus {
        try Self.containerStatus(from: try await callText("GET", Self.containerPath(admin: admin), body: ""))
    }

    /// Started (with no egress, its check run again): how it stands after.
    public func startContainer(admin: Bool = false) async throws -> ContainerStatus {
        try Self.containerStatus(from: try await callText("POST", Self.containerPath(admin: admin) + "/start", body: ""))
    }

    /// Stopped: how it stands after.
    public func stopContainer(admin: Bool = false) async throws -> ContainerStatus {
        try Self.containerStatus(from: try await callText("POST", Self.containerPath(admin: admin) + "/stop", body: ""))
    }

    static func containerPath(admin: Bool) -> String { admin ? "/container/admin" : "/container" }

    /// How it stands, or nil from a server that doesn't say (before 0.64,
    /// or not reached).
    public func sessionsContainer() async -> ContainerStatus? {
        try? await containerStatus()
    }

    /// A new Claude Code or Codex session in it, once its agent has
    /// started there (`{agent, route, title, model, effort, text}`): the session,
    /// as the server lists it; or what the server said in refusing it (off,
    /// not ready, its agent unable to start), as the message thrown.
    public func startSessionInContainer(agent: AgentKind, by route: AgentRoute?, title: String, model: String?, effort: String?,
                                        text: String?) async throws -> SessionInfo {
        var body = Envelope(type: "start")
        // Claude's as before, so a server from before Codex there takes it.
        if agent != .claude { body.agent = agent }
        body.route = route
        body.title = title
        body.model = model
        body.effort = effort
        body.text = text
        let reply: Envelope
        do {
            reply = try await call("POST", "/container/sessions", body)
        } catch {
            if let answer = VisorHost.http?.body(of: error), let said = Self.said(answer) { throw AgentServerError.message(said) }
            throw error
        }
        guard let started = reply.sessions?.first else {
            throw AgentServerError.message(reply.message ?? "The server started no session in its container")
        }
        return started
    }

    /// The Claude credential kept (nil: removed): how it stands after, or
    /// the server's refusal in its words.
    public func setContainerClaudeCredential(_ token: String?) async throws -> ContainerStatus {
        var body = Envelope(type: "claude")
        body.text = token
        do {
            return try Self.containerStatus(from: try await callText(token == nil ? "DELETE" : "POST", "/container/claude",
                                                                     body: token == nil ? "" : body.encoded()))
        } catch {
            if let answer = VisorHost.http?.body(of: error), let said = Self.said(answer) { throw AgentServerError.message(said) }
            throw error
        }
    }

    /// The Claude account `name` kept with `token` (`POST
    /// /api/container/claude {name, token}`), or removed with nil (`DELETE
    /// /api/container/claude/<name>`): how it stands after, or the server's
    /// refusal in its words.
    public func setContainerClaudeAccount(_ name: String, token: String?) async throws -> ContainerStatus {
        let body: JSONValue = .object(["name": .string(name), "token": .string(token ?? "")])
        return try await containerCall(token == nil ? "DELETE" : "POST", token == nil ? "/container/claude/" + name : "/container/claude",
                                       body: token == nil ? "" : body.encoded())
    }

    /// The account preferred and the failover setting (`POST
    /// /api/container/claude/settings {active, failover}`), each left as it
    /// is when nil.
    public func chooseContainerClaudeAccount(active: String?, failover: Bool?) async throws -> ContainerStatus {
        var object: [String: JSONValue] = [:]
        if let active { object["active"] = .string(active) }
        if let failover { object["failover"] = .bool(failover) }
        return try await containerCall("POST", "/container/claude/settings", body: JSONValue.object(object).encoded())
    }

    private func containerCall(_ method: String, _ path: String, body: String) async throws -> ContainerStatus {
        do {
            return try Self.containerStatus(from: try await callText(method, path, body: body))
        } catch {
            if let answer = VisorHost.http?.body(of: error), let said = Self.said(answer) { throw AgentServerError.message(said) }
            throw error
        }
    }

    static func containerStatus(from text: String) throws -> ContainerStatus {
        guard let json = parseJSON(text), let status = ContainerStatus(json: json) else {
            throw AgentServerError.message(Self.said(text) ?? "The server said nothing of its container")
        }
        return status
    }
}

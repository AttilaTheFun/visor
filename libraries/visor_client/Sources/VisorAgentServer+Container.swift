// The Sessions container of a server, as Settings shows it
// (docs/containers.md): `GET /api/container`, and Start, Stop and Restart
// (`POST /api/container/start`, `/stop`, `/restart`), each an admin's call; and as
// Migrate… asks of it, whether it takes sessions now; New Session's
// session started in it (`POST /api/container/sessions`).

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

    /// Restarted, once what it starts from is fetched and checked (it runs
    /// on until then, and stays as it was when that fails): how it stands after.
    public func restartContainer(admin: Bool = false) async throws -> ContainerStatus {
        try Self.containerStatus(from: try await callText("POST", Self.containerPath(admin: admin) + "/restart", body: ""))
    }

    /// Restarted once no session in it works, its sessions starting no new
    /// turn until then: how it stands now (`idleRestart`).
    public func restartContainerWhenIdle(admin: Bool = false) async throws -> ContainerStatus {
        try Self.containerStatus(from: try await callText("POST", Self.containerPath(admin: admin) + "/restart-idle", body: ""))
    }

    /// That called off, or its last word (why it gave up) put away.
    public func cancelContainerRestart(admin: Bool = false) async throws -> ContainerStatus {
        try Self.containerStatus(from: try await callText("POST", Self.containerPath(admin: admin) + "/cancel-restart", body: ""))
    }

    /// A New Disk wanted (`true`) or called off (`false`): when wanted, at
    /// its next start the container gets a fresh, empty disk and the disk
    /// there is set aside to recover from. Says plainly which, so a repeat
    /// can't flip it. How it stands after (`newDiskWanted`).
    public func newDiskContainer(wanted: Bool, admin: Bool = false) async throws -> ContainerStatus {
        try Self.containerStatus(from: try await callText("POST", Self.containerPath(admin: admin) + "/new-disk",
                                                          body: JSONValue.object(["wanted": .bool(wanted)]).encoded()))
    }

    /// Starts adding a read-only disk to the Sessions container: validated at
    /// once, then its whole file read in the background for the SHA-256, which
    /// is compared with `sha256`. The reading's progress is in the container
    /// status; the controls as they are after it started. The disk joins
    /// `containerReadOnlyDisks` once the checksum matches.
    public func addContainerReadOnlyDisk(path: String, place: String, sha256: String) async throws -> ServerControls {
        try await readOnlyDisks("/container/read-only-disks", ["path": .string(path), "place": .string(place), "sha256": .string(sha256)])
    }

    /// The read-only disk at `place` taken out of the list (its file left
    /// alone). The controls as they are after.
    public func removeContainerReadOnlyDisk(place: String) async throws -> ServerControls {
        try await readOnlyDisks("/container/read-only-disks/remove", ["place": .string(place)])
    }

    /// Starts reading the file of the read-only disk at `place` afresh to
    /// compare it with its kept SHA-256; on a match it's set to attach at the
    /// next start. The reading goes on in the background (its progress in the
    /// container status); the controls as they are after it started.
    public func checkContainerReadOnlyDisk(place: String) async throws -> ServerControls {
        try await readOnlyDisks("/container/read-only-disks/check", ["place": .string(place)])
    }

    /// Stops the read-only disk file being read now (adding one, or Check
    /// Again), or clears a finished one that couldn't be matched. The controls
    /// as they are after.
    public func cancelContainerReadOnlyDisk() async throws -> ServerControls {
        try await readOnlyDisks("/container/read-only-disks/cancel", [:])
    }

    private func readOnlyDisks(_ path: String, _ body: [String: JSONValue]) async throws -> ServerControls {
        do {
            return try Self.controls(from: try await callText("POST", path, body: JSONValue.object(body).encoded()))
        } catch {
            if let answer = VisorHost.http?.body(of: error), let said = Self.said(answer) { throw AgentServerError.message(said) }
            throw error
        }
    }

    /// Antigravity in the Sessions container: `install`ed there by Google's
    /// installer, its program `uninstall`ed, or its sign-in and files there
    /// removed (`forget`): how the container stands after.
    public func antigravity(_ action: String) async throws -> ContainerStatus {
        do {
            return try Self.containerStatus(from: try await callText("POST", "/container/antigravity/" + action, body: ""))
        } catch {
            if let answer = VisorHost.http?.body(of: error), let said = Self.said(answer) { throw AgentServerError.message(said) }
            throw error
        }
    }

    /// The programs that can be updated in the Sessions container: none
    /// while it doesn't run, or from a server that has none to tell of.
    public func containerPrograms() async throws -> [ContainerAgentProgram] {
        try Self.containerPrograms(from: try await callText("GET", "/container/programs", body: ""))
    }

    /// `action` done to `program`: `install` (with its version), `previous`,
    /// `image` or `restart`: how they stand after.
    public func containerProgram(_ program: AgentKind, _ action: String, version: String? = nil) async throws -> [ContainerAgentProgram] {
        var body = Envelope(type: "program")
        body.text = version
        do {
            return try Self.containerPrograms(from: try await callText("POST", "/container/programs/\(program.tool)/\(action)", body: body.encoded()))
        } catch {
            if let answer = VisorHost.http?.body(of: error), let said = Self.said(answer) { throw AgentServerError.message(said) }
            throw error
        }
    }

    private static func containerPrograms(from text: String) throws -> [ContainerAgentProgram] {
        guard let programs = parseJSON(text).flatMap(ContainerAgentProgram.list(json:)) else { throw AgentServerError.message("The server doesn't say.") }
        return programs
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

    static func containerStatus(from text: String) throws -> ContainerStatus {
        guard let json = parseJSON(text), let status = ContainerStatus(json: json) else {
            throw AgentServerError.message(Self.said(text) ?? "The server said nothing of its container")
        }
        return status
    }
}

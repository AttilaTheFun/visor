// The REST side of the protocol: one request, one answer (a transcript's
// long poll holds its answer until there is something to say).

import ClaudeTranscript
import MessageCache
import Foundation
import VisorAgent
import VisorProtocol
import VisorSystem

extension VisorServer {
    func transcriptJSON(_ record: SessionRecord, since: Int?, after: String? = nil) -> HTTPResponse {
        .json(record.transcriptEnvelope(since: since, after: after).encoded())
    }

    /// Answers everyone waiting on this session's transcript with the
    /// rows changed since the revision each holds.
    func answerTranscriptWaiters(for record: SessionRecord) {
        guard let waiting = transcriptWaiters.removeValue(forKey: record.info.id), !waiting.isEmpty else { return }
        // A delta while the generation holds; the whole if it moved on.
        for waiter in waiting {
            waiter.respond(transcriptJSON(record, since: waiter.generation == record.generation ? waiter.revision : nil))
        }
    }

    func route(_ request: HTTPRequest, respond answer: @escaping (HTTPResponse) -> Void) {
        let respond = answeringOnlyIfStillIn(request, answer)
        let path = Self.apiPath(request.path.split(separator: "?").first.map(String.init) ?? request.path)
        let parts = path.split(separator: "/").map(String.init)
        if request.method == "POST", parts.count == 2, parts[0] == "migration", authorized(request) {
            return routeMigration(parts[1], body: Envelope.decodeBody(request.body), respond: respond)
        }
        // A session moved to a runner (VisorServer+Driven): answered once
        // its agent here has ended and its resume job is queued.
        if request.method == "POST", parts.count == 3, parts[0] == "sessions", parts[2] == "moveToRunner", authorized(request) {
            let call = RESTCall(request: request, parts: parts, query: Self.query(request.path), body: Envelope.decodeBody(request.body))
            Task { respond(await restMoveToRunner(call)) }
            return
        }
        // Into the Sessions container (VisorServer+ContainerRunner): answered
        // once its agent has started there, or the session is back here.
        // `{"container": "admin", "hours": n}`: into the admin container
        // (VisorServer+AdminPlacements), by whoever the call's credential
        // says; else the Sessions container.
        if request.method == "POST", parts.count == 3, parts[0] == "sessions", parts[2] == "moveToContainer", authorized(request) {
            let call = RESTCall(request: request, parts: parts, query: Self.query(request.path), body: Envelope.decodeBody(request.body))
            let asked = parseJSON(request.body)
            if asked?["container"].string == "admin" {
                let hours = asked?["hours"].int
                Task { respond(await restMoveIntoAdmin(call, hours: hours)) }
                return
            }
            Task { respond(await restMoveToContainer(call)) }
            return
        }
        // Another working directory for a session (VisorServer+SessionFolder):
        // answered once its agent has started there, or again where it was.
        if request.method == "POST", parts.count == 3, parts[0] == "sessions", parts[2] == "folder", authorized(request) {
            let call = RESTCall(request: request, parts: parts, query: Self.query(request.path), body: Envelope.decodeBody(request.body))
            Task { respond(await restMoveFolder(call)) }
            return
        }
        if request.method == "POST", parts.count == 3, parts[0] == "sessions", parts[2] == "moveOutOfAdmin", authorized(request) {
            let call = RESTCall(request: request, parts: parts, query: Self.query(request.path), body: Envelope.decodeBody(request.body))
            return respond(restMoveOutOfAdmin(call))
        }
        // Whether an admin session may administer Visor: the owner's alone
        // to set (VisorServer+Administering).
        if request.method == "POST", parts.count == 3, parts[0] == "sessions", parts[2] == "mayAdminister", authorized(request) {
            let call = RESTCall(request: request, parts: parts, query: Self.query(request.path), body: Envelope.decodeBody(request.body))
            return respond(restMayAdminister(call))
        }
        // Who its native agent commits as (VisorServer+GitIdentity).
        if request.method == "POST", parts.count == 3, parts[0] == "sessions", parts[2] == "git-identity", authorized(request) {
            let call = RESTCall(request: request, parts: parts, query: Self.query(request.path), body: Envelope.decodeBody(request.body))
            return respond(restSetGitIdentity(call))
        }
        if request.method == "POST", parts.count == 3, parts[0] == "sessions", parts[2] == "moveBack", authorized(request) {
            // Answered once the session is back: its runner's agent may hand
            // it back first (VisorServer+HandBack).
            let call = RESTCall(request: request, parts: parts, query: Self.query(request.path), body: Envelope.decodeBody(request.body))
            Task { respond(await restMoveBack(call)) }
            return
        }
        // A session as a session archive, and one imported into the
        // backups store (VisorServer+SessionArchive).
        if request.method == "POST", parts.count == 3, parts[0] == "sessions", parts[2] == "export", authorized(request) {
            let body = Envelope.decodeBody(request.body)
            Task {
                let reply = await exportSession(parts[1], to: body.path)
                respond(reply.type == "error" ? HTTPResponse(reply.message == "No such session" ? 404 : 400, reply.encoded()) : .json(reply.encoded()))
            }
            return
        }
        if request.method == "POST", parts.first == "import", parts.count <= 2, authorized(request) {
            return routeImport(request, parts: parts, respond: respond)
        }
        // A new session in the Sessions container (VisorServer+ContainerRunner).
        if request.method == "POST", parts == ["container", "sessions"], authorized(request) {
            let call = RESTCall(request: request, parts: parts, query: Self.query(request.path), body: Envelope.decodeBody(request.body))
            Task { respond(await restStartSessionInContainer(call)) }
            return
        }
        // Admin sessions: the sessions in the admin container and the trail
        // (VisorServer+AdminPlacements).
        if parts.first == "admin-sessions", authorized(request) {
            return routeAdminSessions(request, parts: parts, respond: respond)
        }
        // The Sessions container (VisorServer+Container).
        if parts.first == "container", authorized(request) {
            return routeContainer(request, parts: parts, respond: respond)
        }
        // Whether an MCP entry's server answers (VisorServer+EntryCheck).
        if request.method == "POST", parts.count == 4, parts[0] == "agent-proxy", parts[1] == "entries", parts[3] == "check", authorized(request) {
            Task { respond(await restCheckEntry(parts[2])) }
            return
        }
        // Sessions backed up to a folder here, and restored from one.
        if parts.first == "backups", authorized(request) {
            return routeBackups(request, parts: parts, respond: respond)
        }
        // Sessions in containers of their own are gone (0.50): starting
        // one, or moving a session into or out of one, is refused.
        if request.method == "POST", parts == ["sessions"], authorized(request), Envelope.decodeBody(request.body).container == true {
            return respond(HTTPResponse(410, Envelope.error(Self.containerSessionsRemoved).encoded()))
        }
        if request.method == "POST", parts.count == 3, parts[0] == "sessions", parts[2] == "contain", authorized(request) {
            return respond(HTTPResponse(410, Envelope.error(Self.containerSessionsRemoved).encoded()))
        }
        if request.method == "GET", parts.count == 1, parts[0] == "account", authorized(request) {
            guard let agent = Self.query(request.path)["agent"].flatMap(AgentKind.init(wire:)) else {
                return respond(HTTPResponse(400, "{\"error\":\"agent required\"}"))
            }
            return answerAccount(of: agent, respond: respond)
        }
        // A subagent's conversation (VisorServer+Subagents.swift).
        if request.method == "GET", parts.count == 4, parts[0] == "sessions", parts[2] == "subagents", authorized(request) {
            guard let record = session(parts[1]) else { return respond(HTTPResponse(404, "{\"error\":\"no such session\"}")) }
            var e = Envelope.transcript(session: record.info.id, entries: subagentTranscript(of: record, agent: parts[3]), streaming: "",
                                        activity: nil, busy: record.info.subagents.first { $0.id == parts[3] }?.running ?? false, error: nil)
            e.id = parts[3]
            return respond(.json(e.encoded()))
        }
        if request.method == "GET", parts.count == 3, parts[0] == "sessions", parts[2] == "commands", authorized(request) {
            guard let record = session(parts[1]) else { return respond(HTTPResponse(404, "{\"error\":\"no such session\"}")) }
            var e = Envelope(type: "commands")
            e.session = record.info.id
            e.commands = commands(for: record)
            return respond(.json(e.encoded()))
        }
        // Its inbox and outbox (docs/agent-mail.md), for the inspector.
        if request.method == "GET", parts.count == 3, parts[0] == "sessions", parts[2] == "mail", authorized(request) {
            guard let record = session(parts[1]) else { return respond(HTTPResponse(404, "{\"error\":\"no such session\"}")) }
            var e = Envelope(type: "mail")
            e.session = record.info.id
            e.inbox = record.mailbox.inbox
            e.outbox = record.mailbox.outbox
            return respond(.json(e.encoded()))
        }
        if request.method == "GET", parts.count == 3, parts[0] == "sessions", parts[2] == "state", authorized(request) {
            guard let record = session(parts[1]) else { return respond(HTTPResponse(404, "{\"error\":\"no such session\"}")) }
            return answerState(of: record, since: Self.query(request.path)["since"].flatMap(Int.init), respond: respond)
        }
        if request.method == "GET", parts.count == 3, parts[0] == "sessions", parts[2] == "earlier", authorized(request) {
            guard let record = session(parts[1]) else { return respond(HTTPResponse(404, "{\"error\":\"no such session\"}")) }
            guard let before = Self.query(request.path)["before"], !before.isEmpty else { return respond(HTTPResponse(400, "{\"error\":\"before?\"}")) }
            return answerEarlier(of: record, before: before, respond: respond)
        }
        if request.method == "GET", parts.count == 1, parts[0] == "sessions", authorized(request) {
            return answerSessions(since: Self.query(request.path)["since"].flatMap(Int.init), respond: respond)
        }
        if request.method == "GET", parts.count == 3, parts[0] == "sessions", parts[2] == "transcript", authorized(request) {
            guard let record = session(parts[1]) else { return respond(HTTPResponse(404, "{\"error\":\"no such session\"}")) }
            record.followFileIfNeeded()
            if record.onRevision == nil { record.onRevision = { [weak self, weak record] in
                guard let self, let record else { return }
                self.answerTranscriptWaiters(for: record)
            } }
            let query = Self.query(request.path)
            let had = (query["since"] ?? query["revision"]).flatMap(Int.init)
            // A delta only for a client of this generation; any other (a
            // first sync, a client from before a restart) gets the whole.
            // (A client that does not say its generation is taken to be
            // current, as before, rather than answered at once with the
            // whole over and over.)
            let current = query["generation"].flatMap(Int.init).map { $0 == record.generation } ?? true
            // A client catching up: the next page of what changed since
            // its revision, after the last row it was given.
            let after = query["after"].flatMap { $0.isEmpty ? nil : $0 }
            // Held only while the client has exactly what there is.
            guard current, had == record.revision, after == nil else {
                return respond(transcriptJSON(record, since: current ? had.map { $0 > record.revision ? -1 : $0 } : nil,
                                              after: current ? after : nil))
            }
            transcriptWaiters[record.info.id, default: []].append((revision: record.revision, generation: record.generation, respond: respond))
            Task { [weak self, weak record] in
                try? await Task.sleep(for: .seconds(Self.transcriptHold))
                guard let self, let record else { return }
                // Still waiting after the hold: answered with what there
                // is (nothing new), so the client asks again.
                self.answerTranscriptWaiters(for: record)
            }
            return
        }
        respond(route(request))
    }

    func route(_ request: HTTPRequest) -> HTTPResponse {
        // Asked without credentials by what keeps the server running.
        if Self.isHealthCheck(request) { return restHealth() }
        guard authorized(request) else { return refusal(request) }
        var path = request.path.split(separator: "?").first.map(String.init) ?? request.path
        path = Self.apiPath(path)
        let parts = path.split(separator: "/").map(String.init)
        let call = RESTCall(request: request, parts: parts, query: Self.query(request.path), body: Envelope.decodeBody(request.body))
        return switch (request.method, parts.count, parts.first) {
        case ("GET", 1, "hello"): restHello(call)
        case ("GET", 1, "search"): restSearch(call)
        case ("GET", 1, "sessions"): restListSessions(call)
        case ("GET", 1, "folders"): restListFolders(call)
        case ("POST", 1, "folders"): restMakeFolder(call)
        case ("GET", 1, "resumable"): restResumable(call)
        case ("GET", 1, "file"): restReadFile(call)
        case ("POST", 1, "file"): restSaveFile(call)
        case ("POST", 1, "relocate"): restRelocateSessions(call)
        case ("GET", 1, "code"): restCode(call)
        case ("GET", 1, "codes"): restCodes(call)
        case ("GET", 1, "versions"): restVersions(call)
        case ("POST", 1, "relay"): restRelay(call)
        case ("POST", 2, "relay") where parts[1] == "deliver": restRelayDeliver(call)
        case ("POST", 2, "relay") where parts[1] == "receipt": restRelayReceipt(call)
        case ("POST", 2, "push") where parts[1] == "key": restSetPushKey(call)
        case ("POST", 2, "push") where parts[1] == "test": restTestPush(call)
        case ("POST", 1, "push"): restRegisterPushDevice(call)
        case ("POST", 2, "ssh") where parts[1] == "keys": restAuthorizeSSHKey(call)
        case ("POST", 3, "ssh") where parts[1] == "keys" && parts[2] == "forget": restForgetSSHKey(call)
        case ("POST", 1, "restart"): restRestart(call)
        case ("GET", 1, "push-proxy"): restPushProxy(call)
        case ("PUT", 1, "push-proxy"): restSetPushProxy(call)
        case ("GET", 1, "mcp"): restMCP(call)
        case ("PUT", 1, "mcp"): restSetMCP(call)
        case (_, 1, "settings"): restSettings(call)
        case (_, 2...3, "agent-proxy") where parts[1] == "entries": restAgentProxyEntries(call)
        case ("POST", 4, "agent-proxy") where parts[1] == "entries" && parts[3] == "restart": restRestartForEntry(call)
        case ("GET", 1, "session-table"): restSessionTable(call)
        case ("POST", 1, "quit"): restQuit(call)
        case ("POST", 1, "sessions"): restStartSession(call)
        case ("POST", 1, "jobs"): restQueueJob(call)
        case (_, 2...3, "runners") where parts[1] == "tokens": restRunnerTokens(call)
        case (_, 1...2, "admin-token"): restAdminToken(call)
        case (_, 1...2, "keys"): restSigningKeys(call)
        case ("DELETE", 2, "sessions"): restEndSession(call)
        case (_, 3, "sessions") where parts[2] == "super-compact": restSuperCompact(call)
        case (_, 4, "sessions") where parts[2] == "super-compact": restSuperCompactStep(call)
        case ("POST", 3, "sessions"): restSessionAction(call)
        default: HTTPResponse(404, "{\"error\":\"not found\"}")
        }
    }

    /// One request, taken apart: its path's parts after `/api`, its query,
    /// and its body as an envelope.
    struct RESTCall {
        let request: HTTPRequest
        let parts: [String]
        let query: [String: String]
        let body: Envelope
    }

    /// The sessions and the catalogs, as `welcome` carries them.
    private func sessionsJSON() -> String { sessionsEnvelope().encoded() }

    /// The client is in (by the path's word or the password): its
    /// name for this computer, whose it is, and a token to log
    /// the socket in with.
    private func restHello(_ call: RESTCall) -> HTTPResponse {
        var e = Envelope.hello(host: hostName, login: "", token: issueToken(byAdmin: isAdminBearer(call.request.authorization),
                                                                                   byOwner: isOwner(call.request)))
        e.id = id
        e.version = Self.version
        if !settings.clientsKeepMessages { e.keepMessages = false }
        // Its sessions' pins (`pin`, `unpin`): what tells a client to offer Pin.
        e.pins = true
        if isStandalone {
            // Reached only where the client found it: nothing more to learn.
            e.standalone = true
        } else {
            e.addresses = ownAddresses
            // Where an SSH client reaches it (`nc -U`), while it listens there.
            if socketListener != nil { e.socket = Self.socketPath }
        }
        return .json(e.encoded())
    }

    /// A device's SSH public key (`text`), into this user's authorized
    /// keys, so the device comes in over SSH next, tagged with the device's
    /// name (`title`).
    private func restAuthorizeSSHKey(_ call: RESTCall) -> HTTPResponse {
        guard let line = call.body.text, !line.isEmpty else { return HTTPResponse(400, Envelope.error("A public key line is required").encoded()) }
        if let problem = authorizeSSHKey(line, device: call.body.title) { return HTTPResponse(400, Envelope.error(problem).encoded()) }
        return .json(Envelope(type: "ssh").encoded())
    }

    /// `POST /api/ssh/keys/forget {text}`: "Forget this device", its key
    /// (`text`) taken out of the authorized keys where Visor added it.
    private func restForgetSSHKey(_ call: RESTCall) -> HTTPResponse {
        guard let line = call.body.text, !line.isEmpty else { return HTTPResponse(400, Envelope.error("A public key line is required").encoded()) }
        if let problem = forgetSSHKey(line) { return HTTPResponse(400, Envelope.error(problem).encoded()) }
        return .json(Envelope(type: "ssh").encoded())
    }

    /// Rows whose words match, across every session: `q` is the
    /// words, each required.
    private func restSearch(_ call: RESTCall) -> HTTPResponse {
        let words = call.query["q"] ?? ""
        // The cache keys a session by the agent's own id; a hit names
        // the session as clients know it.
        let hits = ServerCache.shared.search(words).compactMap { hit -> [String: Any]? in
            guard let record = session(hit.session) else { return nil }
            return ["session": hit.session, "id": hit.messageID, "role": hit.role.rawValue,
                    "snippet": hit.snippet, "title": record.info.title, "cwd": record.info.cwd]
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["type": "search", "query": words, "hits": hits])) ?? Data("{}".utf8)
        return .json(String(decoding: data, as: UTF8.self))
    }

    private func restListSessions(_ call: RESTCall) -> HTTPResponse {
        .json(sessionsEnvelope().encoded())
    }

    private func restListFolders(_ call: RESTCall) -> HTTPResponse {
        var e = Envelope(type: "folders")
        e.path = HostFolders.resolve(call.query["path"] ?? "~")
        e.folders = HostFolders.list(call.query["path"] ?? "~")
        e.exists = HostFolders.exists(call.query["path"] ?? "~")
        return .json(e.encoded())
    }

    private func restMakeFolder(_ call: RESTCall) -> HTTPResponse {
        guard let path = call.body.path, !path.isEmpty else { return HTTPResponse(400, "{\"error\":\"path required\"}") }
        guard HostFolders.make(path) else { return HTTPResponse(400, "{\"error\":\"could not create the folder\"}") }
        var e = Envelope(type: "folders")
        e.path = HostFolders.resolve(path)
        e.folders = HostFolders.list(path)
        return .json(e.encoded())
    }

    private func restResumable(_ call: RESTCall) -> HTTPResponse {
        guard let agent = call.query["agent"].flatMap(AgentKind.init(wire:)) else { return HTTPResponse(400, "{\"error\":\"agent required\"}") }
        var e = Envelope(type: "resumable")
        e.resumable = harnesses.harness(for: agent)?.resumable(cwd: call.query["cwd"] ?? "") ?? []
        return .json(e.encoded())
    }

    /// A picture the transcript named. Base64 in `text`, because
    /// this side of the protocol speaks JSON and nothing else.
    private func restReadFile(_ call: RESTCall) -> HTTPResponse {
        guard let path = call.query["path"], !path.isEmpty else { return HTTPResponse(400, "{\"error\":\"path required\"}") }
        // A container session's transcript names the guest's path: read at
        // the host's.
        guard let data = AgentImages.read(path: containerPathOnHost(path)) else { return HTTPResponse(404, "{\"error\":\"no file there\"}") }
        var e = Envelope(type: "file")
        e.path = path
        e.text = data
        return .json(e.encoded())
    }

    /// Something the user attached: base64 in `text`, a name in
    /// `title`. It is written down and the path comes back, which
    /// is what the agent is then told to look at.
    private func restSaveFile(_ call: RESTCall) -> HTTPResponse {
        guard let data = call.body.text, !data.isEmpty else { return HTTPResponse(400, "{\"error\":\"text required\"}") }
        guard let path = AgentImages.save(base64: data, mediaType: nil, name: call.body.title) else {
            return HTTPResponse(400, Envelope.error("Those were not bytes we could write").encoded())
        }
        var e = Envelope(type: "file")
        e.path = path
        return .json(e.encoded())
    }

    /// A project's folder was renamed or moved. `path` is where it
    /// was, `cwd` where it is now; every session that ran there
    /// follows it.
    private func restRelocateSessions(_ call: RESTCall) -> HTTPResponse {
        guard let from = call.body.path, !from.isEmpty, let to = call.body.cwd, !to.isEmpty else {
            return HTTPResponse(400, "{\"error\":\"path and cwd required\"}")
        }
        guard HostFolders.exists(to) else { return HTTPResponse(400, Envelope.error("There is no folder at \(to)").encoded()) }
        let moved = relocate(from: from, to: to)
        var e = Envelope(type: "sessions")
        e.sessions = moved.map(\.info)
        return .json(e.encoded())
    }

    /// This computer's connection code, as its QR code shows it: the
    /// owner's alone, as it carries the password.
    private func restCode(_ call: RESTCall) -> HTTPResponse {
        guard isOwner(call.request) else { return HTTPResponse(403, Envelope.error(Self.codesAreTheOwners).encoded()) }
        guard let code = connectionCode else { return HTTPResponse(503, Envelope.error("No connection code yet").encoded()) }
        var e = Envelope(type: "code")
        e.text = code.encoded
        return .json(e.encoded())
    }

    /// The APNs key, set from this Mac (a tool, an agent) rather than
    /// in Settings: {"key": <the .p8's text>, "keyID": …, "teamID": …}.
    /// Written, never read back.
    private func restSetPushKey(_ call: RESTCall) -> HTTPResponse {
        let fields = parseJSON(call.request.body)
        if let problem = setAPNsKey(pem: fields?["key"].string ?? "", keyID: fields?["keyID"].string ?? "",
                                    teamID: fields?["teamID"].string ?? "") {
            return HTTPResponse(400, Envelope.error(problem).encoded())
        }
        return .json(Envelope(type: "push").encoded())
    }

    private func restTestPush(_ call: RESTCall) -> HTTPResponse {
        if let problem = sendTestPush() { return HTTPResponse(400, Envelope.error(problem).encoded()) }
        return .json(Envelope(type: "push").encoded())
    }

    /// A device that wants to hear, with the app closed, when a turn
    /// ends or an agent waits.
    private func restRegisterPushDevice(_ call: RESTCall) -> HTTPResponse {
        guard registerPush(call.body) else { return HTTPResponse(400, Envelope.error("A push token and its app are required").encoded()) }
        // Whether pushes will come: the device then leaves them to us.
        var reply = Envelope(type: "push")
        reply.exists = sendsPushes
        return .json(reply.encoded())
    }

    /// The one call an agent can make to replace the server it runs
    /// under: `path` is the new bundle (omit it for a plain restart),
    /// `session` the session to carry on besides the busy ones.
    private func restRestart(_ call: RESTCall) -> HTTPResponse {
        var carry = sessions.filter(\.info.busy).map(\.info.id)
        if let named = call.body.session, !named.isEmpty, !carry.contains(named) { carry.append(named) }
        // An earlier update's watch still running: refused, never two.
        if let watched = relaunchWatched() { return HTTPResponse(409, Envelope.error(watched).encoded()) }
        if let message = relaunch(installing: call.body.path, carrying: carry) {
            return HTTPResponse(400, Envelope.error(message).encoded())
        }
        var e = Envelope(type: "restart")
        e.sessions = sessions.filter { carry.contains($0.info.id) }.map(\.info)
        return .json(e.encoded())
    }

    /// Stops the server: the agents ended (what was running written down
    /// as running, so the next start carries it on), then the process —
    /// once the answer has gone out. How `visor-server stop` asks, which
    /// works the same on every system.
    private func restQuit(_ call: RESTCall) -> HTTPResponse {
        Self.log("asked to stop")
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            quit()
        }
        return .json(Envelope(type: "quit").encoded())
    }

    private func restStartSession(_ call: RESTCall) -> HTTPResponse {
        guard let agent = call.body.agent else { return HTTPResponse(400, "{\"error\":\"agent required\"}") }
        if let refusal = routeRefusal(call.body.route, for: agent) { return HTTPResponse(400, Envelope.error(refusal).encoded()) }
        var e = Envelope(type: "start")
        e.id = call.body.id; e.agent = agent; e.route = call.body.route; e.cwd = call.body.cwd; e.title = call.body.title; e.skipPermissions = call.body.skipPermissions; e.resume = call.body.resume
        perform(e, from: nil)
        let created = session(e.id) ?? sessions.last
        return .json(created.map { Envelope.sessions([$0.info]).encoded() } ?? "{}")
    }

    private func restEndSession(_ call: RESTCall) -> HTTPResponse {
        var e = Envelope(type: "end"); e.session = call.parts[1]
        guard session(e.session) != nil else { return HTTPResponse(404, "{\"error\":\"no such session\"}") }
        perform(e, from: nil)
        return .json(sessionsJSON())
    }

    private func restSessionAction(_ call: RESTCall) -> HTTPResponse {
        let action = call.parts[2]
        guard ["send", "stop", "unqueue", "archive", "unarchive", "restartAgent", "stopAgent", "startAgent", "keepBranch", "continueBranch", "permissions", "notifications", "notificationKind", "pin", "unpin", "settings",
               "approve", "rename", "acknowledge", "signIn", "fork", "side", "endSide", "toSubagent", "closeSubagent", "mcp"].contains(action) else {
            return HTTPResponse(404, "{\"error\":\"unknown action\"}")
        }
        guard let record = session(call.parts[1]) else { return HTTPResponse(404, "{\"error\":\"no such session\"}") }
        var e = call.body
        e.type = action
        e.session = record.info.id
        perform(e, from: nil)
        // A fork answers with the sessions, its new one among them.
        if action == "fork" { return .json(sessionsJSON()) }
        return .json(Envelope.sessions([record.info]).encoded())
    }

    /// The path below `/api`, wherever a front mounted it: most forward
    /// `/api/...` as it is; a reverse proxy may forward `/visor/api/...`
    /// whole, which reads the same.
    static func apiPath(_ path: String) -> String {
        if let range = path.range(of: "/api/") { return "/" + path[range.upperBound...] }
        if path == "/api" || path.hasSuffix("/api") { return "/" }
        return path
    }

    /// A request's query string, decoded.
    static func query(_ path: String) -> [String: String] {
        guard let q = path.split(separator: "?", maxSplits: 1).dropFirst().first else { return [:] }
        var out: [String: String] = [:]
        for pair in q.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard let key = kv.first?.removingPercentEncoding else { continue }
            out[key] = kv.count > 1 ? (kv[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? kv[1]) : ""
        }
        return out
    }
}

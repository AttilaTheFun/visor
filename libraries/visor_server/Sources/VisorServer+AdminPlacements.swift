// Admin sessions (docs/containers.md, "Admin sessions"): a session moved
// into the admin container, whose relayed streams alone have the admin
// credentials attached (never the guest's), by the computer's owner from a
// signed-in client, by the admin token, or by an agent already there, with
// move_into_admin (answerAdminMove: keyed on the agent its token named, as
// this server started it there). Agents can't ask for it; agent and runner
// tokens are refused on every REST route.
// It's moved out by any of those, by its own agent (release_admin), or by
// its time running out (the hours its mover chose, if any): its agent there
// let go at once, then the session placed in the Sessions container if
// that takes sessions, else back on this computer, its conversation taken
// from the admin area by the server (never by starting its admin agent
// again). Every move is in the trail (AdminPlacements). No agent ever runs
// in the admin container without a current placement (mayRunInAdmin).

import ClaudeTranscript
import Foundation
import VisorProtocol

extension VisorServer {
    /// What a mover may give a placement: an hour to a week.
    static let adminHoursAllowed = 1...(7 * 24)

    // MARK: Moves

    /// `id` moved into the admin container by `mover`, back by itself
    /// after `hours` if given: from this computer, or from the Sessions
    /// container (its conversation copied into the admin area as data).
    /// Refused for a session that isn't a Claude Code one, is archived,
    /// working, in the admin container already, or that the admin container
    /// can't take now.
    package func moveIntoAdmin(_ id: String, by mover: String, hours: Int? = nil) async -> Result<AdminPlacement, AgentJobRefusal> {
        guard let record = session(id) else { return .failure(AgentJobRefusal("No such session.")) }
        let title = record.info.title
        if let hours, !Self.adminHoursAllowed.contains(hours) {
            return .failure(AgentJobRefusal("`hours` is \(Self.adminHoursAllowed.lowerBound) to \(Self.adminHoursAllowed.upperBound) (a week)."))
        }
        if container(of: record) == .admin { return .failure(AgentJobRefusal("“\(title)” is in the admin container already.")) }
        if record.info.agent != .claude { return .failure(AgentJobRefusal("The admin container carries on Claude Code sessions for now.")) }
        if record.info.archived { return .failure(AgentJobRefusal("“\(title)” is archived: unarchive it first.")) }
        if record.info.busy { return .failure(AgentJobRefusal("“\(title)” is working: move it once its turn has ended.")) }
        if record.driven, container(of: record) == nil, !isDialIn(record) {
            return .failure(AgentJobRefusal("“\(title)” runs on a runner: move it back to this computer first."))
        }
        let now = Date().timeIntervalSince1970
        var placement = AdminPlacement(id: UUID().uuidString.lowercased(), session: id, title: title, movedBy: mover, at: now,
                                       until: hours.map { now + Double($0) * 3600 })
        // Kept first: what places it there asks for it (mayRunInAdmin).
        adminPlacements.keep(placement)
        if let why = await tryPlacingInAdmin(record) {
            placement.state = .out
            placement.ended = Date().timeIntervalSince1970
            placement.endedBy = mover
            placement.why = "not moved in: \(why)"
            adminPlacements.keep(placement)
            Self.log("admin: \(title) (\(id)) not moved into the admin container by \(mover): \(why)")
            return .failure(AgentJobRefusal(why))
        }
        auditAdmin(.movedIn, placement, by: mover, detail: placement.until.map { "until \(Self.adminTime($0))" } ?? "until moved out")
        adminPlacementChanged(id)
        scheduleAdminExpiry()
        Self.log("admin: \(title) (\(id)) moved into the admin container by \(mover), "
            + (placement.until.map { "until \(Self.adminTime($0))" } ?? "until moved out"))
        tellAdmin(record, Self.adminWelcome(placement))
        return .success(placement)
    }

    /// `id` moved out of the admin container by `who`: its agent there let
    /// go at once, the session placed back.
    package func moveOutOfAdmin(_ id: String, by who: String, why: String = "moved out") -> Result<AdminPlacement, AgentJobRefusal> {
        guard let placement = adminPlacements.active(for: id) else {
            return .failure(AgentJobRefusal("That session isn't in the admin container."))
        }
        return .success(endPlacement(placement, by: who, why: why, expired: false))
    }

    /// release_admin: `caller` out of the admin container, by its own agent.
    func releaseAdmin(_ ask: Envelope, caller: SessionRecord) -> Envelope {
        var reply = Envelope(type: "agent_result")
        reply.id = ask.id
        switch moveOutOfAdmin(caller.info.id, by: "its own agent", why: "released by its agent") {
        case .success: reply.text = "This session leaves the admin container now, and carries on without the owner's rights."
        case .failure: reply.text = "This session isn't in the admin container."
        }
        return reply
    }

    // MARK: Admin agents as movers

    /// The admin session `agent` is, as a mover: the session `session` only
    /// if this server started `agent` in the admin container for it, it
    /// carries the session on still, and the session has a current
    /// placement. `session` and `agent` are the driver's, from the token
    /// the agent's wrapper presented (DriverService), never what the agent
    /// says; an agent ended, replaced or moved out is no mover.
    func adminMover(session: String, agent: String) -> SessionRecord? {
        guard let record = self.session(session), !record.info.archived, !agent.isEmpty,
              adminPlacements.active(for: session) != nil, container(of: record) == .admin,
              let move = record.move, move.agent.lowercased() == agent.lowercased(),
              containerRunner.container(of: agent) == .admin else { return nil }
        return record
    }

    /// An admin session as the trail names it.
    static func adminMoverLabel(_ record: SessionRecord) -> String { "an admin session (\(record.info.title))" }

    /// move_into_admin or move_out_of_admin (`mode`), asked by the agent
    /// `agent` of `session`: another session (`fields["session"]`) moved,
    /// if the asker is an admin session (adminMover) and that session isn't
    /// working; `hours` as a client's.
    package func answerAdminMove(_ mode: String, fields: [String: JSONValue], session: String, agent: String?) async -> (ok: Bool, text: String) {
        guard let agent, let mover = adminMover(session: session, agent: agent) else {
            Self.log("admin: \(mode) asked by \(session)'s agent, which isn't in the admin container: refused")
            return (false, "Only an agent in Visor's admin container moves sessions into or out of it, and this session isn't there.")
        }
        guard let target = fields["session"]?.string, !target.isEmpty, let record = self.session(target) else {
            return (false, "No such session here: name it by its id, from list_sessions.")
        }
        if record === mover {
            return (false, mode == "moveIntoAdmin" ? "This session is in the admin container already."
                : "To leave the admin container, call release_admin.")
        }
        if record.info.busy { return (false, "“\(record.info.title)” is working: move it once its turn has ended.") }
        let by = Self.adminMoverLabel(mover)
        if mode == "moveIntoAdmin" {
            var hours: Int?
            if let given = fields["hours"], !given.isNull {
                guard let number = given.double ?? given.string.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }),
                      number == number.rounded() else {
                    return (false, "`hours` is a whole number of hours, or left out for until moved out.")
                }
                hours = Int(number)
            }
            switch await moveIntoAdmin(target, by: by, hours: hours) {
            case .success(let placement):
                return (true, "“\(record.info.title)” is in the admin container now, "
                    + (placement.until.map { "until \(Self.adminTime($0))." } ?? "until it's moved out."))
            case .failure(let refusal): return (false, refusal.reason)
            }
        }
        switch moveOutOfAdmin(target, by: by) {
        case .success: return (true, "“\(record.info.title)” is out of the admin container now.")
        case .failure(let refusal): return (false, refusal.reason)
        }
    }

    /// `placement` ended (moved out, or its time ran out): kept and said,
    /// and its session out of the admin container if it's there.
    @discardableResult
    func endPlacement(_ placement: AdminPlacement, by who: String, why: String, expired: Bool) -> AdminPlacement {
        var ended = placement
        ended.state = .out
        ended.ended = Date().timeIntervalSince1970
        ended.endedBy = who
        ended.why = why
        adminPlacements.keep(ended)
        if expired { auditAdmin(.expired, ended, by: who, detail: why) }
        adminPlacementChanged(placement.session)
        scheduleAdminExpiry()
        Self.log("admin: \(placement.title) (\(placement.session)) out of the admin container, by \(who): \(why)")
        if let record = session(placement.session), container(of: record) == .admin {
            leaveAdminContainer(record, placement: ended, why: why)
        }
        return ended
    }

    // MARK: Placing

    /// Nil once `record` is placed in the admin container; why not otherwise.
    private func tryPlacingInAdmin(_ record: SessionRecord) async -> String? {
        guard let admin = adminContainer else { return Self.noAdminContainerEngine }
        let status = await admin.status()
        guard status.takesSessions else { return Self.containerRefusal(status, .admin) }
        if container(of: record) == .sessions, var move = record.move {
            // From the Sessions container: the same conversation, copied as
            // data into the admin area, in a folder of its own there; its
            // agent there let go first.
            // Folders and keys are the guests' paths; the files are copied at
            // the host's.
            guard let area = admin.sessionsShare, let shared = sessionsContainer?.sessionsShare else {
                return "the Sessions container's or the admin container's folder isn't known"
            }
            let id = record.info.id
            let folder = SessionFolders(sessions: area.guest).folder(agent: .claude, id: id)
            do {
                try FileManager.default.createDirectory(atPath: admin.onHost(folder), withIntermediateDirectories: true)
                try copyConversation(move.resumeOnRunner, fromClaude: Self.containerClaudeFolder(sessions: shared.host),
                                     fromKey: ReturnedConversationIntake.runnerKey(for: move.workingDirectory),
                                     toClaude: Self.containerClaudeFolder(sessions: area.host),
                                     toKey: ReturnedConversationIntake.runnerKey(for: folder))
            } catch {
                return "its conversation couldn't be copied into the admin area: \((error as? ReturnedConversationIntake.Refusal)?.why ?? "\(error)")"
            }
            Self.log("admin: moving \(record.info.title) (\(id)) from the Sessions container into the admin container, in \(folder)")
            move.runsOn = PlacedContainer.admin.rawValue
            move.workingDirectory = folder
            containerRunner.release(session: id, after: .seconds(1))
            record.move = move
            saveArchiveNow()
            return resumeInContainer(record, why: "carrying on, moved into the admin container,") ? nil : "it couldn't start there"
        }
        switch await moveToContainer(record.info.id, into: .admin) {
        case .success: return nil
        case .failure(let refusal): return refusal.reason
        }
    }

    /// `record` out of the admin container: its agent there let go at once
    /// (a second's grace, then TERM, then KILL), then placed in the
    /// Sessions container if it takes sessions, else back on this computer
    /// on the conversation in the container's Claude folder.
    func leaveAdminContainer(_ record: SessionRecord, placement: AdminPlacement?, why: String) {
        guard container(of: record) == .admin, var move = record.move else { return }
        let id = record.info.id
        record.process.stop()
        containerRunner.release(session: id, after: .seconds(1))
        Self.log("admin: \(record.info.title) (\(id)) leaves the admin container: \(why)")
        // Before the engines are given (a server's start): nothing starts
        // it in the admin container meanwhile (startInContainer refuses one
        // without a placement), and the admin engine's arrival takes it out.
        guard sessionsContainer != nil || adminContainer != nil else {
            Self.log("admin: \(record.info.title) (\(id)) leaves the admin container once the containers are given")
            return
        }
        Task {
            let sessions = await sessionsContainer?.status()
            guard container(of: record) == .admin, record.move?.agent == move.agent else { return }
            if let placement { auditAdmin(.movedOut, placement, by: placement.endedBy ?? "Visor", detail: sessions?.takesSessions == true ? "into the Sessions container"
                                                                                                                  : "back to this computer") }
            if sessions?.takesSessions == true, let box = sessionsContainer, let shared = box.sessionsShare {
                // Its conversation copied out of the admin area (out is
                // safe), into the folder it works in in the Sessions
                // container: where it worked before, or one of its own.
                let cwd = (move.cwd as NSString).expandingTildeInPath
                // `cwd` is this computer's folder (a session moved in from here)
                // or the container's own (one started there).
                let kept = box.shares.guest(forHost: cwd) ?? (Self.isInside(cwd, shared.guest) ? cwd : nil)
                let folder = kept ?? SessionFolders(sessions: shared.guest).folder(agent: .claude, id: id)
                if let area = engine(for: .admin)?.sessionsShare {
                    do {
                        try FileManager.default.createDirectory(atPath: box.onHost(folder), withIntermediateDirectories: true)
                        try copyConversation(move.resumeOnRunner, fromClaude: Self.containerClaudeFolder(sessions: area.host),
                                             fromKey: ReturnedConversationIntake.runnerKey(for: move.workingDirectory),
                                             toClaude: Self.containerClaudeFolder(sessions: shared.host),
                                             toKey: ReturnedConversationIntake.runnerKey(for: folder))
                    } catch {
                        Self.log("admin: \(record.info.title) (\(id))'s conversation wasn't copied out of the admin area: \(error)")
                    }
                }
                move.runsOn = PlacedContainer.sessions.rawValue
                move.workingDirectory = folder
                record.move = move
                tellAdmin(record, "This session was moved out of the admin container (\(why)): it carries on in the Sessions container, "
                    + "without the owner's rights.")
                resumeInContainer(record, why: "carrying on, out of the admin container, in the Sessions container,")
                return
            }
            returnHomeFromAdmin(record, why: why)
        }
    }

    /// `record` back on this computer from the admin container, with its
    /// conversation taken from the container's Claude folder by the server
    /// (held to a hand-back's rules: ReturnedConversationIntake), never by
    /// starting its agent there again.
    private func returnHomeFromAdmin(_ record: SessionRecord, why: String) {
        guard let move = record.move else { return }
        let conversation = move.conversation.isEmpty ? move.resumeOnRunner : move.conversation
        // This computer's path of it: the guest's, for one that began in a
        // container (VisorServer+Driven's moveBack).
        let cwd = containerPathOnHost(((move.cwd.isEmpty ? record.info.cwd : move.cwd) as NSString).expandingTildeInPath)
        var returned: String?
        var notReturned: String?
        do {
            returned = try takeConversationFromContainer(record, conversation: conversation, cwd: cwd)
        } catch {
            notReturned = (error as? ReturnedConversationIntake.Refusal)?.why ?? "\(error)"
        }
        bringBack(record, resume: returned ?? knownConversation(of: record), cwd: cwd, why: "back from the admin container: \(why)", loud: true,
                  handedBack: returned != nil, notReturned: returned == nil ? (notReturned ?? "its conversation wasn't found") : nil)
    }

    /// The conversation `conversation` of `record`'s agent, read from the
    /// container's Claude folder and put in this computer's for `cwd`:
    /// its file, its own folder and the project's memory. Its id.
    private func takeConversationFromContainer(_ record: SessionRecord, conversation: String, cwd: String) throws -> String {
        // Read at the host's path of the container's Claude folder.
        guard let move = record.move, let sessions = (engine(for: .admin)?.sessionsShare ?? sessionsContainer?.sessionsShare)?.host else {
            throw ReturnedConversationIntake.Refusal(.unsafe, "no container folder to take it from")
        }
        let folder = ClaudeSessionFiles.configDirectory()
        let target = HandBackTarget(session: record.info.id, agent: move.agent, cwd: cwd, claudeFolder: folder,
                                    key: ClaudeSessionFiles.projectDirectoryName(for: cwd), limits: handBackLimits, free: freeBytes(folder))
        let intake = try ReturnedConversationIntake(target: target, harness: "claude", workingDirectory: move.workingDirectory,
                                                    sessionID: conversation)
        let key = ReturnedConversationIntake.runnerKey(for: move.workingDirectory)
        let project = URL(fileURLWithPath: Self.containerClaudeFolder(sessions: sessions), isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true).appendingPathComponent(key, isDirectory: true)
        var places: [(String, URL)] = []
        let file = project.appendingPathComponent("\(conversation).jsonl")
        guard FileManager.default.fileExists(atPath: file.path) else {
            intake.discard()
            throw ReturnedConversationIntake.Refusal(.unsafe, "\(conversation) isn't in the container's Claude folder")
        }
        places.append(("projects/\(key)/\(conversation).jsonl", file))
        for sub in [conversation, "memory"] {
            let base = project.appendingPathComponent(sub, isDirectory: true)
            guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
            for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                let relative = String(url.standardizedFileURL.path.dropFirst(base.standardizedFileURL.path.count + 1))
                places.append(("projects/\(key)/\(sub)/\(relative)", url))
            }
        }
        do {
            for (place, url) in places {
                try intake.take(place: place, data: try Data(contentsOf: url), last: true)
            }
            let staged = try intake.finish()
            let placement = try staged.place(stamp: Self.backupStamp(Date()))
            Self.log("admin: \(record.info.title) (\(record.info.id))'s conversation taken from the admin container: "
                + "\(placement.placed.count) placed, \(placement.replaced.count) in place of shorter ones, \(placement.kept.count) kept")
            return placement.conversation ?? conversation
        } catch {
            intake.discard()
            throw error
        }
    }

    // MARK: Expiry, and the server's start

    /// The expiry watch set again: asleep until the first placement's time
    /// is up, then those whose time is up moved out.
    func scheduleAdminExpiry() {
        adminPlacements.expiry?.cancel()
        guard let first = adminPlacements.inside.compactMap(\.until).min() else {
            adminPlacements.expiry = nil
            return
        }
        let wait = max(0, first - Date().timeIntervalSince1970)
        adminPlacements.expiry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000) + 50))
            guard !Task.isCancelled else { return }
            self?.expireAdmin()
        }
    }

    /// Every placement whose time is up, moved out; the watch set again.
    func expireAdmin() {
        let now = Date().timeIntervalSince1970
        for placement in adminPlacements.inside where (placement.until ?? .infinity) <= now {
            endPlacement(placement, by: "its time running out", why: "its time ran out", expired: true)
        }
        scheduleAdminExpiry()
    }

    /// At the server's start: each session's placement said, those whose
    /// time ran out meanwhile moved out, and, once the admin engine is
    /// given, a session placed in the admin container with no placement
    /// taken out before anything starts there.
    package func takeUpAdmin() {
        for record in sessions { record.info.adminPlacement = adminPlacements.active(for: record.info.id) }
        expireAdmin()
        guard adminContainer != nil else { return }
        for record in sessions where container(of: record) == .admin && !mayRunInAdmin(record.info.id) {
            leaveAdminContainer(record, placement: nil, why: "it has no admin placement")
        }
    }

    /// Whether `session` may have an agent in the admin container now: a
    /// placement whose time isn't up. What every start there asks first.
    func mayRunInAdmin(_ session: String) -> Bool {
        guard let active = adminPlacements.active(for: session) else { return false }
        return (active.until ?? .infinity) > Date().timeIntervalSince1970
    }

    // MARK: Telling

    /// `session`'s info's placement as it stands, sent to the clients.
    func adminPlacementChanged(_ session: String) {
        guard let record = self.session(session) else { return }
        record.info.adminPlacement = adminPlacements.active(for: session)
        broadcastSessions()
    }

    /// A write the admin container made to GitHub as the owner
    /// (agent-proxy's AdminGitHub), kept in the trail with the sessions
    /// placed there then: a stream of the container's can't be pinned to one
    /// of them, so none is named alone. `summary` is the write's line (its
    /// method and path, or its refs, and GitHub's status): never a header, a
    /// body or the token.
    public func adminGitHubWrote(_ summary: String, repository: String) {
        let inside = adminPlacements.inside
        let titles = inside.map(\.title).joined(separator: ", ")
        adminPlacements.record(AdminAuditEntry(at: Date().timeIntervalSince1970, event: .githubWrite, request: "",
                                               session: inside.map(\.session).joined(separator: ","),
                                               title: titles.isEmpty ? "no session placed" : titles,
                                               by: "the admin container", detail: summary))
        Self.log("admin: GitHub as the owner: \(summary)" + (repository.isEmpty ? "" : " (\(repository))")
            + ", with \(inside.isEmpty ? "no session" : titles) in the admin container")
    }

    /// A tool call an admin container agent made to Nimbus with the admin
    /// key (agent-proxy's AdminMCP), kept in the trail as its session's: the
    /// token said whose it is. `summary` is the call's line (the server, its
    /// tools, the status): never its arguments, a header or the key.
    public func adminNimbusCalled(session: String, summary: String) {
        keepCall(.nimbusCall, session: session, summary: summary)
        Self.log("admin: Nimbus as the admin: \(summary), by \(self.session(session)?.info.title ?? session) (\(session))")
    }

    /// The same for a tool called on a server that is for the admin container alone.
    public func adminToolCalled(session: String, summary: String) {
        keepCall(.toolCall, session: session, summary: summary)
        Self.log("admin: a tool server's tool: \(summary), by \(self.session(session)?.info.title ?? session) (\(session))")
    }

    private func keepCall(_ event: AdminAuditEntry.Event, session: String, summary: String) {
        let title = self.session(session)?.info.title ?? session
        adminPlacements.record(AdminAuditEntry(at: Date().timeIntervalSince1970, event: event,
                                               request: adminPlacements.active(for: session)?.id ?? "", session: session,
                                               title: title, by: "an admin session (\(title))",
                                               detail: summary))
    }

    /// Whether the admin container's Nimbus calls carry the admin key: the
    /// key kept (AgentProxySettings.adminNimbusKeyName), or why not. Said
    /// where this server has an admin container.
    var adminNimbusStanding: OwnerGitHubStanding {
        if case .found(let key) = Self.secrets.lookup(AgentProxySettings.secretKey(AgentProxySettings.adminNimbusKeyName)), !key.isEmpty {
            return OwnerGitHubStanding(acting: true, said: "present")
        }
        return OwnerGitHubStanding(acting: false, said: "no Nimbus admin key (agent-proxy secret-set admin/nimbus/authorization): "
            + "the admin container's Nimbus calls go on with the ordinary credential")
    }

    func auditAdmin(_ event: AdminAuditEntry.Event, _ placement: AdminPlacement, by: String, detail: String = "") {
        adminPlacements.record(AdminAuditEntry(at: Date().timeIntervalSince1970, event: event, request: placement.id,
                                               session: placement.session, title: placement.title, by: by, detail: detail))
    }

    /// Words for `record`'s agent from Visor, at its next turn.
    func tellAdmin(_ record: SessionRecord, _ words: String) {
        record.enqueue("[Visor: \(words)]", origin: .system)
        deliverQueued(record)
    }

    /// What a session is told as it moves in: one with hours leaves when
    /// its task is done; one without lives there until the owner says.
    static func adminWelcome(_ placement: AdminPlacement) -> String {
        "This session was moved into the admin container by \(placement.movedBy), "
            + (placement.until.map { "until \(adminTime($0))" } ?? "until moved out: it lives here now")
            + ". Here GitHub and Nimbus calls act with the owner's rights: ask the owner before each admin action, "
            + "unless the owner has already given a standing OK for that kind. "
            + (placement.until == nil ? "Don't call release_admin by yourself, only when the owner asks for it."
                : "Call release_admin when the admin task is done.")
    }

    static func adminTime(_ seconds: Double) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm z"
        return format.string(from: Date(timeIntervalSince1970: seconds))
    }

    // MARK: REST

    /// `GET /api/admin-sessions`: the sessions in the admin container, then
    /// the latest moved out, and the trail's last steps: 50 of each kind of
    /// call, 200 of all else. The moves are
    /// the sessions' own routes: `POST /api/sessions/<id>/moveToContainer
    /// {"container": "admin", "hours": n}` and `…/moveOutOfAdmin`.
    func routeAdminSessions(_ request: HTTPRequest, parts: [String], respond: @escaping (HTTPResponse) -> Void) {
        guard request.method == "GET", parts.count == 1 else { return respond(HTTPResponse(404, "{\"error\":\"not found\"}")) }
        let placements = adminPlacements.inside + adminPlacements.placements.filter { !$0.isActive }.suffix(50).reversed()
        var body: [String: JSONValue] = ["placements": .array(placements.map(\.json)),
                                         "audit": .array(adminPlacements.recent().map(\.json))]
        // Whether its Nimbus calls carry the admin key, where it has an admin container.
        if adminContainer != nil { body["nimbus"] = adminNimbusStanding.json }
        let listed = body
        // Who the admin container's GitHub acts as, where this server can
        // say (the Mac's shared sign-in: `ownerGitHub`); asked off the reply.
        guard let ownerGitHub else { return respond(.json(JSONValue.object(listed).encoded())) }
        Task {
            var answer = listed
            answer["github"] = await ownerGitHub().json
            respond(.json(JSONValue.object(answer).encoded()))
        }
    }

    /// `POST /api/sessions/<id>/moveToContainer {"container": "admin", "hours": n}`:
    /// the session, once moved in; refused, saying why.
    func restMoveIntoAdmin(_ call: RESTCall, hours: Int?) async -> HTTPResponse {
        switch await moveIntoAdmin(call.parts[1], by: adminCaller(call.request), hours: hours) {
        case .success: return .json(Envelope.sessions(session(call.parts[1]).map { [$0.info] } ?? []).encoded())
        case .failure(let refusal): return HTTPResponse(400, Envelope.error(refusal.reason).encoded())
        }
    }

    /// `POST /api/sessions/<id>/moveOutOfAdmin`: the placement, ended.
    func restMoveOutOfAdmin(_ call: RESTCall) -> HTTPResponse {
        switch moveOutOfAdmin(call.parts[1], by: adminCaller(call.request)) {
        case .success(let placement): return .json(placement.json.encoded())
        case .failure(let refusal): return HTTPResponse(400, Envelope.error(refusal.reason).encoded())
        }
    }

    /// Who a REST call is, for the trail: never more than its credential says.
    func adminCaller(_ request: HTTPRequest) -> String {
        if isAdminBearer(request.authorization) { return "the admin token" }
        if isOwnApp(request) { return "this Mac's Visor" }
        if request.trusted { return "a client at the socket file" }
        return "a signed-in client"
    }
}

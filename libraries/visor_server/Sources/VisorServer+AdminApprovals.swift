// Admin sessions (docs/containers.md, "Admin sessions"): a session's agent
// asks for admin rights (request_admin, with why and for how long), the
// computer's owner approves or denies it, and an approved session is placed
// in the admin container, whose relayed streams alone have the admin
// credentials attached (never the guest's). It ends by a revoke (any
// signed-in client, the admin token, its own agent's release_admin), or
// by its time running out; its agent in the admin container is let go at
// once, and the session placed back: in the Sessions container if that
// takes sessions, else on this computer, its conversation returned from
// the container's Claude folder by the server itself (never by starting
// its admin agent again). Every step is in the trail (AdminApprovals).
//
// Approving is the owner's alone, and proven (the approver keys): it has
// no route yet. `approveAdmin` is what that route will call.

import ClaudeTranscript
import Foundation
import VisorProtocol

extension VisorServer {
    /// What an agent may ask for: a minute to a week; an hour when it
    /// doesn't say.
    static let adminMinutesAllowed = 1...(7 * 24 * 60)
    static let adminMinutesDefault = 60

    // MARK: Its agent's tools

    /// request_admin: a pending request for `caller`, in place of a pending
    /// one before it; the owner told (a push). One approved already is
    /// said, not asked again.
    func requestAdmin(_ ask: Envelope, caller: SessionRecord) -> Envelope {
        var reply = Envelope(type: "agent_result")
        reply.id = ask.id
        let reason = (ask.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else {
            reply.error = "request_admin needs a `reason`: what this session needs admin rights for, said for the person who approves it."
            return reply
        }
        let minutes = ask.rows ?? Self.adminMinutesDefault
        guard Self.adminMinutesAllowed.contains(minutes) else {
            reply.error = "`minutes` is \(Self.adminMinutesAllowed.lowerBound) to \(Self.adminMinutesAllowed.upperBound) (a week)."
            return reply
        }
        let id = caller.info.id
        if let active = adminApprovals.active(for: id) {
            if active.state == .approved {
                reply.text = "This session is approved for admin already" + (active.until.map { " until \(Self.adminTime($0))" } ?? ", until revoked")
                    + " (request \(active.id))."
                return reply
            }
            endAdmin(active, as: .withdrawn, by: "its agent", why: "a newer request took its place")
        }
        let request = AdminRequest(id: UUID().uuidString.lowercased(), session: id, title: caller.info.title, reason: String(reason.prefix(500)),
                                   minutes: minutes, asked: Date().timeIntervalSince1970)
        adminApprovals.keep(request)
        auditAdmin(.requested, request, by: "its agent", detail: "\(minutes) minutes: \(request.reason)")
        adminRequestChanged(id)
        push(Self.pushName(for: caller.info), "Asks for admin: " + Self.lockScreenText(request.reason), session: id, kind: "waiting")
        Self.log("admin: \(caller.info.title) (\(id)) asks for admin for \(minutes) minutes (request \(request.id))")
        reply.text = "Asked (request \(request.id)), for \(minutes) minutes. The computer's owner approves or denies it in Visor; "
            + "you're told either way. Until then, carry on without admin rights. Once approved, this session carries on in the admin "
            + "container, where GitHub and Nimbus calls act with the owner's rights: ask the owner before each admin action."
        return reply
    }

    /// release_admin: `caller`'s request withdrawn, or its approval given
    /// up (it leaves the admin container).
    func releaseAdmin(_ ask: Envelope, caller: SessionRecord) -> Envelope {
        var reply = Envelope(type: "agent_result")
        reply.id = ask.id
        guard let active = adminApprovals.active(for: caller.info.id) else {
            reply.text = "This session has no admin request or approval."
            return reply
        }
        let was = active.state
        endAdmin(active, as: .withdrawn, by: "its agent", why: "given up by its agent")
        reply.text = was == .approved ? "Admin rights given up: this session leaves the admin container now."
                                      : "Request \(active.id) withdrawn."
        return reply
    }

    // MARK: The owner's answers

    /// Approved, by `approver`, for `minutes` (the request's own unless
    /// given; nil: until revoked), and the session placed in the admin
    /// container (at once if it can be; otherwise once its turn ends or the
    /// container can take it). Refused for one that isn't pending.
    package func approveAdmin(_ id: String, by approver: String, minutes: Int?? = nil) -> Result<AdminRequest, AgentJobRefusal> {
        guard var request = adminApprovals.request(id) else { return .failure(AgentJobRefusal("No such admin request.")) }
        guard request.state == .pending else { return .failure(AgentJobRefusal("Request \(id) is \(request.state.rawValue), not pending.")) }
        guard let record = session(request.session), !record.info.archived else {
            return .failure(AgentJobRefusal("Its session is gone or archived."))
        }
        let now = Date().timeIntervalSince1970
        let given = minutes ?? request.minutes
        request.state = .approved
        request.decided = now
        request.decidedBy = approver
        request.minutes = given
        request.until = given.map { now + Double($0) * 60 }
        adminApprovals.keep(request)
        auditAdmin(.approved, request, by: approver, detail: request.until.map { "until \(Self.adminTime($0))" } ?? "until revoked")
        adminRequestChanged(request.session)
        scheduleAdminExpiry()
        Self.log("admin: \(record.info.title) (\(record.info.id)) approved by \(approver), "
            + (request.until.map { "until \(Self.adminTime($0))" } ?? "until revoked"))
        Task { await placeApproved(request.id) }
        return .success(request)
    }

    /// Denied by `who`: its agent told.
    package func denyAdmin(_ id: String, by who: String) -> Result<AdminRequest, AgentJobRefusal> {
        guard let request = adminApprovals.request(id) else { return .failure(AgentJobRefusal("No such admin request.")) }
        guard request.state == .pending else { return .failure(AgentJobRefusal("Request \(id) is \(request.state.rawValue), not pending.")) }
        return .success(endAdmin(request, as: .denied, by: who, why: "denied"))
    }

    /// Revoked by `who` (pending or approved): its session out of the
    /// admin container at once.
    package func revokeAdmin(_ id: String, by who: String, why: String = "revoked") -> Result<AdminRequest, AgentJobRefusal> {
        guard let request = adminApprovals.request(id) else { return .failure(AgentJobRefusal("No such admin request.")) }
        guard request.isActive else { return .failure(AgentJobRefusal("Request \(id) has ended already (\(request.state.rawValue)).")) }
        return .success(endAdmin(request, as: .revoked, by: who, why: why))
    }

    /// `request` ended as `state`: kept and said, its agent told, and its
    /// session out of the admin container if it's there.
    @discardableResult
    func endAdmin(_ request: AdminRequest, as state: AdminRequest.State, by who: String, why: String) -> AdminRequest {
        var ended = request
        let wasApproved = request.state == .approved
        ended.state = state
        if state == .denied {
            ended.decided = Date().timeIntervalSince1970
            ended.decidedBy = who
        } else {
            ended.ended = Date().timeIntervalSince1970
            ended.endedBy = who
        }
        ended.why = why
        adminApprovals.keep(ended)
        auditAdmin(Self.auditEvent(state), ended, by: who, detail: why)
        adminRequestChanged(request.session)
        scheduleAdminExpiry()
        Self.log("admin: request \(request.id) of \(request.title) (\(request.session)) \(state.rawValue) by \(who): \(why)")
        if let record = session(request.session) {
            if container(of: record) == .admin {
                leaveAdminContainer(record, request: ended, why: "its admin approval was \(state.rawValue) by \(who)")
            } else if who != "its agent" {
                tellAdmin(record, wasApproved ? "Your admin approval has ended (\(state.rawValue) by \(who)): carry on without admin rights."
                                              : "Your admin request was \(state.rawValue) by \(who): carry on without admin rights.")
            }
        }
        return ended
    }

    static func auditEvent(_ state: AdminRequest.State) -> AdminAuditEntry.Event {
        switch state {
        case .pending: .requested
        case .approved: .approved
        case .denied: .denied
        case .revoked: .revoked
        case .expired: .expired
        case .withdrawn: .withdrawn
        }
    }

    // MARK: Placing

    /// An approved request's session placed in the admin container: from
    /// this computer (moveToContainer), or from the Sessions container (its
    /// agent there let go, a new one started in the admin container on the
    /// same conversation). A session mid-turn, or a container that can't
    /// take it, is tried again every `adminPlacementRetry` while the
    /// approval lasts, its session told why it waits.
    func placeApproved(_ id: String) async {
        var told = false
        while let request = adminApprovals.request(id), request.state == .approved, let record = session(request.session) {
            if container(of: record) == .admin { return }
            let why = await tryPlacingInAdmin(record)
            guard let why else {
                auditAdmin(.movedIn, request, by: "Visor", detail: "into the admin container")
                tellAdmin(record, "Your admin request was approved by \(request.decidedBy ?? "the owner")"
                    + (request.until.map { ", until \(Self.adminTime($0))" } ?? ", until revoked")
                    + ". This session now runs in the admin container, where GitHub and Nimbus calls act with the owner's rights. "
                    + "Ask the owner before each admin action.")
                return
            }
            if !told {
                told = true
                Self.log("admin: \(record.info.title) (\(record.info.id)) waits to be placed in the admin container: \(why)")
                broadcast(record.apply(.notice(Self.dated("Approved for admin; it moves into the admin container once it can: \(why)"))),
                          session: record)
            }
            try? await Task.sleep(for: adminPlacementRetry)
        }
    }

    /// Nil once `record` is placed in the admin container; why not otherwise.
    private func tryPlacingInAdmin(_ record: SessionRecord) async -> String? {
        if record.info.busy { return "its turn is under way" }
        guard let admin = adminContainer else { return Self.noAdminContainerEngine }
        let status = await admin.status()
        guard status.takesSessions else { return Self.containerRefusal(status, .admin) }
        if container(of: record) == .sessions, var move = record.move {
            // From the Sessions container: the same conversation, copied as
            // data into the admin area, in a folder of its own there; its
            // agent there let go first.
            guard let area = admin.sharedFolders.first, let shared = sessionsContainer?.sharedFolders.first else {
                return "the Sessions container's or the admin container's folder isn't known"
            }
            let id = record.info.id
            let folder = SessionFolders(sessions: area).folder(agent: .claude, id: id)
            do {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try copyConversation(move.resumeOnRunner, fromClaude: Self.containerClaudeFolder(sessions: shared),
                                     fromKey: ReturnedConversationIntake.runnerKey(for: move.workingDirectory),
                                     toClaude: Self.containerClaudeFolder(sessions: area),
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
            return resumeInContainer(record, why: "carrying on, approved for admin, in the admin container,") ? nil : "it couldn't start there"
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
    func leaveAdminContainer(_ record: SessionRecord, request: AdminRequest?, why: String) {
        guard container(of: record) == .admin, var move = record.move else { return }
        let id = record.info.id
        record.process.stop()
        containerRunner.release(session: id, after: .seconds(1))
        Self.log("admin: \(record.info.title) (\(id)) leaves the admin container: \(why)")
        // Before the engines are given (a server's start): nothing starts
        // it in the admin container meanwhile (startInContainer refuses one
        // without an approval), and the admin engine's arrival takes it out.
        guard sessionsContainer != nil || adminContainer != nil else {
            Self.log("admin: \(record.info.title) (\(id)) leaves the admin container once the containers are given")
            return
        }
        Task {
            let sessions = await sessionsContainer?.status()
            guard container(of: record) == .admin, record.move?.agent == move.agent else { return }
            if let request { auditAdmin(.movedOut, request, by: "Visor", detail: sessions?.takesSessions == true ? "into the Sessions container"
                                                                                                                  : "back to this computer") }
            if sessions?.takesSessions == true, let shared = sessionsContainer?.sharedFolders.first {
                // Its conversation copied out of the admin area (out is
                // safe), into the folder it works in in the Sessions
                // container: where it worked before, or one of its own.
                let cwd = (move.cwd as NSString).expandingTildeInPath
                let folder = Self.isInside(cwd, shared) ? cwd : SessionFolders(sessions: shared).folder(agent: .claude, id: id)
                if let area = engine(for: .admin)?.sharedFolders.first {
                    do {
                        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                        try copyConversation(move.resumeOnRunner, fromClaude: Self.containerClaudeFolder(sessions: area),
                                             fromKey: ReturnedConversationIntake.runnerKey(for: move.workingDirectory),
                                             toClaude: Self.containerClaudeFolder(sessions: shared),
                                             toKey: ReturnedConversationIntake.runnerKey(for: folder))
                    } catch {
                        Self.log("admin: \(record.info.title) (\(id))'s conversation wasn't copied out of the admin area: \(error)")
                    }
                }
                move.runsOn = PlacedContainer.sessions.rawValue
                move.workingDirectory = folder
                record.move = move
                tellAdmin(record, "Your admin rights have ended (\(why)): this session carries on in the Sessions container, without them.")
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
        let cwd = ((move.cwd.isEmpty ? record.info.cwd : move.cwd) as NSString).expandingTildeInPath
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
        guard let move = record.move, let sessions = engine(for: .admin)?.sharedFolders.first ?? sessionsContainer?.sharedFolders.first else {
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

    /// The expiry watch set again: asleep until the first approval ends,
    /// then those that have ended expired.
    func scheduleAdminExpiry() {
        adminApprovals.expiry?.cancel()
        guard let first = adminApprovals.approved.compactMap(\.until).min() else {
            adminApprovals.expiry = nil
            return
        }
        let wait = max(0, first - Date().timeIntervalSince1970)
        adminApprovals.expiry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000) + 50))
            guard !Task.isCancelled else { return }
            self?.expireAdmin()
        }
    }

    /// Every approval whose time is up, expired; the watch set again.
    func expireAdmin() {
        let now = Date().timeIntervalSince1970
        for request in adminApprovals.approved where (request.until ?? .infinity) <= now {
            endAdmin(request, as: .expired, by: "its expiry", why: "its time ran out")
        }
        scheduleAdminExpiry()
    }

    /// At the server's start: each session's request said, the ended
    /// approvals expired, a session placed in the admin container with no
    /// approval taken out, and approvals not yet placed placed.
    package func takeUpAdmin() {
        for record in sessions { record.info.adminRequest = adminApprovals.active(for: record.info.id) }
        expireAdmin()
        guard adminContainer != nil else { return }
        for record in sessions where container(of: record) == .admin {
            if adminApprovals.active(for: record.info.id)?.state != .approved {
                leaveAdminContainer(record, request: nil, why: "it has no admin approval")
            }
        }
        for request in adminApprovals.approved {
            if let record = session(request.session), container(of: record) != .admin {
                Task { await placeApproved(request.id) }
            }
        }
    }

    /// Whether `session` may have an agent in the admin container now: an
    /// approval that hasn't ended. What startInContainer asks before every
    /// start there.
    func mayRunInAdmin(_ session: String) -> Bool {
        guard let active = adminApprovals.active(for: session), active.state == .approved else { return false }
        return (active.until ?? .infinity) > Date().timeIntervalSince1970
    }

    // MARK: Telling

    /// `session`'s info's request as it stands, sent to the clients.
    func adminRequestChanged(_ session: String) {
        guard let record = self.session(session) else { return }
        record.info.adminRequest = adminApprovals.active(for: session)
        broadcastSessions()
    }

    func auditAdmin(_ event: AdminAuditEntry.Event, _ request: AdminRequest, by: String, detail: String = "") {
        adminApprovals.record(AdminAuditEntry(at: Date().timeIntervalSince1970, event: event, request: request.id, session: request.session,
                                              title: request.title, by: by, detail: detail))
    }

    /// Words for `record`'s agent from Visor, at its next turn.
    func tellAdmin(_ record: SessionRecord, _ words: String) {
        record.enqueue("[Visor: \(words)]", origin: .system)
        deliverQueued(record)
    }

    /// An agent's words as a push shows them on a lock screen: one line,
    /// no control characters, at most `limit` characters (cut with "…").
    nonisolated static func lockScreenText(_ text: String, limit: Int = 120) -> String {
        let line = String(text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return line.count <= limit ? line : String(line.prefix(limit - 1)) + "…"
    }

    static func adminTime(_ seconds: Double) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm z"
        return format.string(from: Date(timeIntervalSince1970: seconds))
    }

    // MARK: REST

    /// `GET /api/admin-sessions`: the requests (pending and approved, then
    /// the latest ended) and the trail's last 200 steps; `POST
    /// /api/admin-sessions/<id>/revoke {text: why}` and `/deny`. No route
    /// approves: that's the owner's alone, by an approver's key.
    func routeAdminSessions(_ request: HTTPRequest, parts: [String], respond: @escaping (HTTPResponse) -> Void) {
        let who = adminCaller(request)
        switch (request.method, parts.count, parts.count == 3 ? parts[2] : nil) {
        case ("GET", 1, nil):
            let requests = adminApprovals.requests.filter(\.isActive) + adminApprovals.requests.filter { !$0.isActive }.suffix(50).reversed()
            let body: JSONValue = .object(["requests": .array(requests.map(\.json)),
                                           "audit": .array(adminApprovals.recent(200).map(\.json))])
            respond(.json(body.encoded()))
        case ("POST", 3, "revoke"):
            let why = Envelope.decodeBody(request.body).text?.trimmingCharacters(in: .whitespacesAndNewlines)
            respond(adminAnswer(revokeAdmin(parts[1], by: who, why: why.flatMap { $0.isEmpty ? nil : $0 } ?? "revoked")))
        case ("POST", 3, "deny"):
            respond(adminAnswer(denyAdmin(parts[1], by: who)))
        case ("POST", 3, "approve"):
            respond(HTTPResponse(403, Envelope.error("Approving is the owner's alone, with an approver's key, which this server doesn't take yet.")
                .encoded()))
        default:
            respond(HTTPResponse(404, "{\"error\":\"not found\"}"))
        }
    }

    private func adminAnswer(_ result: Result<AdminRequest, AgentJobRefusal>) -> HTTPResponse {
        switch result {
        case .success(let request): .json(request.json.encoded())
        case .failure(let refusal): HTTPResponse(400, Envelope.error(refusal.reason).encoded())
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

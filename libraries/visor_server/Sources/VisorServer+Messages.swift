// What clients say over the socket, and what agents ask of the other
// sessions.

import ClaudeTranscript
import MessageCache
import Foundation
import VisorProtocol
import VisorSystem

extension VisorServer {
    /// What a client that asks for a session in a container of its own, or
    /// to move one into or out of one, is told: those are gone (0.50).
    static let containerSessionsRemoved = "Sessions in containers of their own were removed in Visor 0.50: sessions run on the computer."

    func handle(_ envelope: Envelope, from client: ClientConnection) {
        // An agent's own request over the socket (the old host path's MCP
        // server and permission shim): agents ask through their wrappers
        // and the driver now (VisorServer+DrivenAsks).
        if envelope.type == "approval_request" || envelope.type == "agent" {
            client.sendLast(.error("Agents ask through agent-wrapper now, not over the socket"))
            return
        }
        if !client.authenticated {
            guard envelope.type == "login" else { client.send(.error("Log in first")); return }
            client.clientID = envelope.client
            let vouched = asksNothing(of: client.headers, peer: client.peer)
            // An address locked out for wrong passwords is told so, whatever
            // it shows (PasswordThrottle); but not one let in for nothing: a
            // front's clients may share its address, and one's wrong
            // passwords don't shut the others out.
            if !client.trusted, !vouched, let wait = passwordThrottle.retryAfter(client.clientAddress) {
                Self.log("\(describe(client)) was refused: its address is locked out for wrong passwords")
                client.sendLast(.error(Self.lockedOut(retryAfter: wait)))
                return
            }
            // Each compared whole (SecretToken).
            let byPassword = SecretToken.same(envelope.password, password)
            let byToken = SecretToken.any(tokens, is: envelope.token)
            // The admin token too, as the password or the token (the
            // probes' and tools' login): it is the REST side's admin already.
            let byAdminToken = adminToken.admits(envelope.password) || adminToken.admits(envelope.token)
            guard client.trusted || vouched || byPassword || byToken || byAdminToken else {
                Self.log("\(describe(client)) was refused: wrong password or token")
                let showed = !(envelope.password ?? "").isEmpty || !(envelope.token ?? "").isEmpty
                // Made to a name the server doesn't know (AskedHost).
                let elsewhere = settings.asksNothing && front == nil
                // Each was compared, so each wrong one counts, behind a front too.
                if showed { wrongPassword(from: client.clientAddress) }
                client.sendLast(.error(elsewhere && !BrowserOrigin.isWebClient(client.headers) ? Self.unknownName : "Wrong password"))
                return
            }
            // One let in for nothing gives its address no second chance at the
            // password, whatever it shows: it wasn't held to a lockout.
            if !vouched, byPassword || byToken || byAdminToken { passwordThrottle.succeeded(client.clientAddress) }
            client.authenticated = true
            client.signedInByPassword = (byPassword || byToken) && !client.trusted && !vouched && !byAdminToken
            if vouched, let front { client.user = front.person(client.headers).id }
            Self.log("\(describe(client)) signed in\(client.user.map { " as \($0)" } ?? "") (\(signedIn) signed in now)")
            client.send(Envelope.welcome(host: hostName, sessions: sessions.map(\.info), catalogs: catalogs()))
            return
        }
        perform(envelope, from: client)
    }

    /// A command, from a WebSocket client or the REST side (no client).
    func perform(_ envelope: Envelope, from client: ClientConnection?) {
        switch envelope.type {
        case "start": performStart(envelope, from: client)
        case "send": performSend(envelope)
        case "stop": performStop(envelope)
        case "unqueue": performUnqueue(envelope)
        case "acknowledge": performAcknowledge(envelope)
        case "earlier": performEarlier(envelope, from: client)
        case "subscribe": performSubscribe(envelope, from: client)
        case "unsubscribe": performUnsubscribe(envelope, from: client)
        case "signIn": performSignIn(envelope)
        case "permissions": performPermissions(envelope)
        case "notifications": performNotifications(envelope)
        case "notificationKind": performNotificationKind(envelope)
        case "pin": performPin(envelope, pinned: true)
        case "unpin": performPin(envelope, pinned: false)
        case "approve": performApprove(envelope)
        case "settings": performSettings(envelope)
        case "rename": performRename(envelope)
        case "archive": performArchive(envelope)
        case "unarchive": performUnarchive(envelope)
        case "restart": performRestart(envelope, from: client)
        case "restartAgent": performRestartAgent(envelope)
        case "stopAgent": performStopAgent(envelope)
        case "startAgent": performStartAgent(envelope)
        case "keepBranch": performKeepBranch(envelope)
        case "continueBranch": performContinueBranch(envelope)
        case "end": performEnd(envelope)
        case "fork": performFork(envelope, from: client)
        case "side": performSide(envelope)
        case "endSide": performEndSide(envelope)
        case "toSubagent": performToSubagent(envelope, from: client)
        case "closeSubagent": performCloseSubagent(envelope)
        case "mcp": performMCPSwitch(envelope, from: client)
        case "contain": performContain(envelope, from: client)
        // A client's heartbeat: answered at once, to that client only.
        case "ping": client?.send(.pong())
        // What a client of 0.31 or before says to a terminal session:
        // there are none here to take it, and an error would read there
        // as a failed connection.
        case "mode", "input", "resize": break
        default:
            client?.send(.error("Unknown message \(envelope.type)"))
        }
    }

    private func performStart(_ envelope: Envelope, from client: ClientConnection?) {
        // Sessions in containers of their own are gone (0.50): a client
        // that still asks for one is told so.
        if envelope.container == true {
            client?.send(.error(Self.containerSessionsRemoved))
            return
        }
        guard let agent = envelope.agent else { return }
        guard agent.startable else {
            client?.send(.error("That agent is no longer available in Visor: start the session with Claude Code or Codex."))
            return
        }
        guard agent.runsNatively else {
            client?.send(.error("\(agent.title) runs in the Sessions container alone: choose it under Runs on."))
            return
        }
        // One moved or restored here (no client's) is kept all the same: it
        // says why its agent can't start, and starts once its route is here.
        if let client, let refusal = routeRefusal(envelope.route, for: agent) {
            client.send(.error(refusal))
            return
        }
        let id = envelope.id ?? UUID().uuidString
        let resumed = !(envelope.resume ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var cwd = (envelope.cwd?.isEmpty == false ? envelope.cwd! : "~")
        // A new session's own folder, where the server keeps one per
        // session, whatever folder was asked for. One that resumes a
        // conversation keeps the folder it was given: the conversation is
        // kept under it (a move here puts it under the folder it planned).
        if let folders = sessionFolders, !resumed {
            cwd = folders.folder(agent: agent, id: id)
            try? FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        }
        let skip = envelope.skipPermissions ?? true
        let given = (envelope.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Sessions live under their folder (the project), so the default
        // name is the agent's, numbered within the project.
        let resolvedCWD = HostFolders.resolve(cwd)
        let siblings = sessions.filter { HostFolders.resolve($0.info.cwd) == resolvedCWD && $0.info.agent == agent && $0.info.route == envelope.route }.count
        let title = given.isEmpty ? "\(envelope.route?.title(of: agent) ?? agent.title) \(siblings + 1)" : String(given.prefix(60))
        let resume = (envelope.resume ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var info = withPermissions(SessionInfo(id: id, agent: agent, cwd: cwd, title: title, skipPermissions: skip,
                                               created: Date().timeIntervalSince1970))
        info.route = envelope.route
        // A resumed session shows what was said before it moved here.
        let past = resume.isEmpty ? [] : (harnesses.harness(for: agent)?.transcript(id: resume, cwd: cwd, limit: SessionRecord.servedRows) ?? [])
        let record = SessionRecord(info: info, process: makeProcess(info, resume: resume.isEmpty ? nil : resume), entries: past)
        if !resume.isEmpty { record.refreshResume() }
        sessions.append(record)
        if let client { record.subscribers.insert(ObjectIdentifier(client)) }
        Self.log("session started: \(title) (\(info.agentTitle)) in \(cwd)\(resume.isEmpty ? "" : ", resuming \(resume)")")
        saveArchiveNow()
        broadcastSessions()
    }

    /// A message from a client for a session's agent. One that can't be
    /// taken is said in the log, with the reason: the log said nothing of
    /// a send, taken or not (26 Nov 2026).
    private func performSend(_ envelope: Envelope) {
        guard let record = session(envelope.session) else {
            Self.log("a message was not taken: there is no session \(envelope.session ?? "(none named)") here")
            return
        }
        guard let text = envelope.text else {
            Self.log("a message for \(record.info.title) (\(record.info.id)) was not taken: it had no text")
            return
        }
        // Sent again under the same id, its first answer lost: taken once,
        // and answered as it was.
        if let id = envelope.id, !id.isEmpty, !record.takeSend(id) {
            Self.log("a message for \(record.info.title) (\(record.info.id)) came again (\(id)): it was taken the first time")
            return
        }
        // Writing to an archived session brings it back, same parameters.
        if record.info.archived { unarchive(record) }
        deliver(text, to: record, images: envelope.images ?? [])
    }

    private func performStop(_ envelope: Envelope) {
        guard let record = session(envelope.session) else { return }
        // The turn ends; the process stays. A Claude chat takes a control
        // message, and anything without its own way to end a turn falls
        // back to stopping (Codex spawns per turn, so the next message
        // starts a fresh one regardless).
        record.process.interrupt()
    }

    /// No `text`: drop the lot. With one: drop that message.
    private func performUnqueue(_ envelope: Envelope) {
        guard let record = session(envelope.session) else { return }
        let mail = record.queuedMail
        record.unqueue(envelope.text)
        let left = record.queuedMail
        withdraw(mail.filter { !left.contains($0) }, from: record)
        saveArchive()
        broadcastSessions()
    }

    private func performAcknowledge(_ envelope: Envelope) {
        guard let record = session(envelope.session) else { return }
        record.notice = nil
        stateChanged(record)
        saveArchive()
    }

    /// Rows before the first one the client shows, from what is
    /// here or from the cache.
    private func performEarlier(_ envelope: Envelope, from client: ClientConnection?) {
        guard let client, let record = session(envelope.session), let before = envelope.before else { return }
        Task { client.send(await record.earlier(before: before)) }
    }

    /// The client left the session: nothing more of it goes there until it
    /// follows the session again.
    private func performUnsubscribe(_ envelope: Envelope, from client: ClientConnection?) {
        guard let client, let record = session(envelope.session) else { return }
        record.subscribers.remove(ObjectIdentifier(client))
    }

    private func performSubscribe(_ envelope: Envelope, from client: ClientConnection?) {
        guard let client, let record = session(envelope.session) else { return }
        record.subscribers.insert(ObjectIdentifier(client))
        // Bound before any turn: what the file says reaches subscribers
        // whether or not an agent of ours has run.
        if !record.isBound { bind(record) }
        record.followFileIfNeeded()
        client.send(record.transcriptEnvelope)
        // Everything that is not the record, in one piece, so a window
        // that opens mid-turn misses none of it.
        client.send(record.ephemeralEnvelope)
    }

    private func performPermissions(_ envelope: Envelope) {
        guard let record = session(envelope.session), let asked = envelope.skipPermissions else { return }
        // A contained session always auto-approves (VisorServer+Permissions):
        // a client's ask for manual is refused, and told the session as it
        // stays.
        let skip = withPermissions({ var info = record.info; info.skipPermissions = asked; return info }()).skipPermissions
        if asked != skip { Self.log("\(record.info.title): permission prompts stay skipped, in a container") }
        guard record.info.skipPermissions != skip else {
            broadcastSessions()
            return
        }
        record.setPermissions(skip: skip)
        // Claude's mode is a launch flag: the process restarts (resumed by
        // session id) once idle. Codex spawns per turn and just picks it up.
        // A driven session's agent is restarted on its runner instead:
        // stopped, it would end its job there (resumeDriven).
        if record.info.agent == .claude {
            if record.info.busy {
                record.restartWhenIdle = true
            } else if record.driven {
                resumeDriven(record, why: "restarting, for its new settings, the agent of")
            } else {
                record.process.stop()
            }
        }
        broadcastSessions()
    }

    private func performApprove(_ envelope: Envelope) {
        guard let record = session(envelope.session), let id = envelope.id, let allow = envelope.allow else { return }
        guard let pending = record.info.pendingApproval, pending.id == id else { return }
        // A driven agent's permission prompt (or its question): to its
        // wrapper, through the driver; else a question the agent asked.
        if !record.process.decide(id, allow: allow, answers: allow ? envelope.answers : nil) {
            guard pending.questions != nil else { return }
            record.process.answer(id, with: allow ? envelope.answers : nil)
        }
        record.setPendingApproval(nil)
        broadcast(.approval(session: record.info.id, nil), session: record)
        broadcastSessions()
    }

    private func performSettings(_ envelope: Envelope) {
        guard let record = session(envelope.session) else { return }
        let model = envelope.model ?? record.info.model
        let effort = envelope.effort ?? record.info.effort
        let effortChanged = effort != record.info.effort
        // The chosen model chosen again, when the agent didn't take it or
        // ran on another: asked for once more, where that takes no restart.
        let again = !effortChanged && envelope.model != nil && model == record.info.model && missedModel(record)
        let modelChanged = model != record.info.model || again
        guard modelChanged || effortChanged else { return }
        let refused = record.info.modelRefused != nil
        record.setSettings(model: model, effort: effort)
        if again { record.askModel() }
        // Back to the one it stayed on when it refused another: it has it.
        if refused, !again, catalog(for: record).isChosen(model, running: record.info.reportedModel) == true { record.modelTaken() }
        saveArchive()
        // Under a wrapper that takes a model change live (protocol 3): sent
        // down, and the harness that runs takes it, mid-turn or not, with
        // no restart: Codex's and Antigravity's model and effort, Claude's model. Claude's
        // effort is a launch option, so a change of it still restarts.
        if record.driven, let driven = record.process as? HandingBackProcess, driven.takesModelLive,
           record.info.agent != .claude || !effortChanged {
            if modelChanged || effortChanged { driven.changeModel(model, effort: effort) }
            if let move = record.move {
                var kept = move
                kept.model = model ?? ""
                kept.effort = effort ?? ""
                record.move = kept
            }
            return broadcastSessions()
        }
        // Claude's flags are launch flags: restart (resumed) once idle.
        // A driven session's agent is restarted on its runner instead:
        // stopped, it would end its job there (resumeDriven).
        if record.info.agent == .claude {
            if record.info.busy {
                record.restartWhenIdle = true
            } else if record.driven {
                resumeDriven(record, why: "restarting, for its new settings, the agent of")
            } else {
                record.process.stop()
            }
        }
        broadcastSessions()
    }

    /// Whether a session's agent, which takes a model with no restart, isn't
    /// on the chosen one: it refused it, or its last turn ran on another.
    private func missedModel(_ record: SessionRecord) -> Bool {
        guard record.driven, (record.process as? HandingBackProcess)?.takesModelLive == true, record.info.modelAsked != true else { return false }
        return record.info.modelRefused != nil
            || catalog(for: record).isChosen(record.info.model, running: record.info.reportedModel) == false
    }

    private func performRename(_ envelope: Envelope) {
        guard let record = session(envelope.session) else { return }
        let title = (envelope.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        record.setTitle(String(title.prefix(60)))
        saveArchive()
        broadcastSessions()
    }

    private func performArchive(_ envelope: Envelope) {
        guard let record = session(envelope.session), !record.info.archived else { return }
        archive(record)
    }

    private func performUnarchive(_ envelope: Envelope) {
        guard let record = session(envelope.session), record.info.archived else { return }
        unarchive(record)
    }

    private func performKeepBranch(_ envelope: Envelope) {
        guard let record = session(envelope.session), record.wentOnElsewhere else { return }
        record.keepBranch()
        saveArchive()
        broadcastSessions()
    }

    private func performContinueBranch(_ envelope: Envelope) {
        guard let record = session(envelope.session), record.wentOnElsewhere else { return }
        continueOtherBranch(record)
    }

    /// A running agent restarted. A stopped one is started (what a client
    /// of 0.34 or before, which offers only Restart, means by it); one
    /// starting or stopping is left to get there.
    /// Into a container, or out of one: gone (0.50), and the client that
    /// asked is told so.
    private func performContain(_ envelope: Envelope, from client: ClientConnection?) {
        client?.send(.error(Self.containerSessionsRemoved))
    }

    private func performRestartAgent(_ envelope: Envelope) {
        guard let record = session(envelope.session), !record.info.archived else { return }
        switch record.info.agentState {
        case .running?: restartAgent(record)
        case .stopped?: startAgent(record)
        default: break
        }
    }

    private func performStopAgent(_ envelope: Envelope) {
        guard let record = session(envelope.session), !record.info.archived, record.info.agentState == .running else { return }
        stopAgent(record)
    }

    private func performStartAgent(_ envelope: Envelope) {
        guard let record = session(envelope.session), !record.info.archived, record.info.agentState == .stopped else { return }
        startAgent(record)
    }

    /// Quitting the app kills every agent, so an agent that wants a
    /// new build of the server cannot install it itself: it dies
    /// half-way. Here the server does it — a relauncher that outlives
    /// us swaps the bundle and starts it again, naming the sessions
    /// to carry on (this one included, by default).
    private func performRestart(_ envelope: Envelope, from client: ClientConnection?) {
        var carry = sessions.filter(\.info.busy).map(\.info.id)
        if let named = envelope.session, !carry.contains(named) { carry.append(named) }
        if let message = relaunch(installing: envelope.path, carrying: carry) {
            client?.send(.error(message))
        }
    }

    private func performEnd(_ envelope: Envelope) {
        guard let record = session(envelope.session) else { return }
        record.process.stop()
        if isDialIn(record) { nativeWrappers.release(session: record.info.id) }
        record.markEnded()
        sessions.removeAll { $0 === record }
        leaveBoxes(of: record, delete: true)
        mcpProxy.forget(session: record.info.id)
        dropWaiters(for: record.info.id)
        jobs?.forget(session: record.info.id)
        containerRunner.release(session: record.info.id)
        Self.log("session ended: \(record.info.title)")
        saveArchiveNow()
        tidyMailFiles()
        broadcastSessions()
    }

    /// What an agent asked of the other sessions, answered: `mode` is the
    /// ask, `client` the asking session, `session` the one it is about.
    /// Only the agents this server started hold a token, each its own
    /// session's (its JWT's `sub`): one can't ask as another.
    func agentReply(_ envelope: Envelope) -> Envelope {
        guard let caller = agentSession(envelope.client, presenting: envelope.token, for: Self.scope(of: envelope)) else {
            var reply = Envelope(type: "agent_result")
            reply.id = envelope.id
            reply.error = "Not an agent of this computer"
            return reply
        }
        return agentReply(envelope, caller: caller)
    }

    /// The same, from `caller`, already known to be the session asking.
    func agentReply(_ envelope: Envelope, caller: SessionRecord) -> Envelope {
        answer(envelope, from: caller.info.id, named: caller.displayName, on: nil)
    }

    /// What heads a message from one agent to another: the session and the
    /// computer it came from and the one it is for, each by name and id, so
    /// an agent never takes it for the user's or for another session's,
    /// and answers exactly where it came from.
    static func agentMessageHeader(from: RelayEndpoint, to: RelayEndpoint) -> String {
        "[Message from the Visor session “\(from.sessionName)” (\(from.session)) on \(from.serverName) (server \(from.server)), "
            + "to this session “\(to.sessionName)” (\(to.session)) on \(to.serverName) — not from the user. "
            + "To answer, use send_message with session \(from.session) and server \(from.server).]"
    }

    /// The ask answered for this server's sessions: from one of its own
    /// agents, or (`computer` set) from an agent on another server whose
    /// message a client carried here.
    func answer(_ envelope: Envelope, from caller: String, named name: String, on computer: RelayEndpoint?, file: MailFile? = nil) -> Envelope {
        var reply = Envelope(type: "agent_result")
        reply.id = envelope.id
        let others = sessions.filter { $0.info.id != caller && !$0.info.ended && !$0.info.archived }
        switch envelope.mode {
        case "sessions":
            reply.text = others.isEmpty ? "No other sessions." : others.map { record in
                let info = record.info
                return "\(info.id) — \(record.displayName) (\(info.agentTitle), \(info.busy ? "working" : "idle")) in \(info.cwd)"
                    + Self.wrapperLine(info.wrapperVersion, shipped: nativeWrappers.knownShippedVersion)
            }.joined(separator: "\n")
        case "send":
            // Mail for a session a Super Compact carried on goes to the last
            // of its chain of continuations (VisorServer+SuperCompactCutover).
            let forwarded = forwarding(envelope.session)
            if let refusal = forwarded.refusal {
                reply.error = refusal
                return reply
            }
            guard let target = others.first(where: { $0.info.id == forwarded.session }) else {
                reply.error = forwarded.hops == 0 ? "No other session with that id; list_sessions names them."
                    : "Not sent: \(envelope.session ?? "") was carried on as \(forwarded.session ?? ""), which is archived or ended; "
                    + "list_sessions names the sessions there are."
                return reply
            }
            guard let text = envelope.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                reply.error = "Nothing to send."
                return reply
            }
            // Who sent it (session and computer, by name and id), for the
            // inbox, or for the header of a turn that is never taken for
            // the user's (VisorServer+Mail.swift). A message carried here
            // keeps the relay's id, as its sender's outbox has it.
            let from = computer ?? RelayEndpoint(server: id, serverName: hostName, session: caller, sessionName: name)
            let messageID = envelope.messageID ?? UUID().uuidString.lowercased()
            let inbox = target.takesMail
            let busy = mail(text, from: from, to: target, messageID: messageID, here: computer == nil, file: file)
            var to = "“\(target.displayName)” (\(target.info.id)) on \(hostName)"
            if let asked = envelope.session, forwarded.hops > 0 {
                let through = forwarded.hops == 1 ? "" : " through \(forwarded.hops) continuations"
                to += " (forwarded: \(asked) was carried on as \(target.info.id)\(through), which is the session to write to from now on)"
            }
            if target.driven {
                reply.text = busy
                    ? "Queued for \(to), message id \(messageID): it is working, and takes it when its turn ends, or sooner with read_inbox."
                    : "Sent to \(to), message id \(messageID)."
            } else if inbox {
                reply.text = "Delivered to the inbox of \(to), message id \(messageID): its agent is told it has mail"
                    + (busy ? " when its turn ends." : ".")
            } else {
                reply.text = busy ? "Queued for \(to): it is working and takes it when its turn ends." : "Sent to \(to)."
            }
            reply.messageID = messageID
            reply.busy = busy
        case "read":
            guard let target = others.first(where: { $0.info.id == envelope.session }) else {
                reply.error = "No other session with that id; list_sessions names them."
                return reply
            }
            let count = max(1, min(envelope.rows ?? 10, 50))
            reply.text = target.entries.suffix(count).map { row in
                let words = row.text.count > 2000 ? String(row.text.prefix(2000)) + "…" : row.text
                let calls = row.activities.isEmpty ? "" : " [" + row.activities.joined(separator: "; ") + "]"
                return "\(row.role.rawValue): \(words)\(calls)"
            }.joined(separator: "\n\n")
        default:
            reply.error = "Unknown request"
        }
        return reply
    }
}

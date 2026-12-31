// What a session that may administer Visor (VisorServer+Administering) does
// to the others: its restart_agent restarts any idle agent, or all of them
// one after another, though nothing of theirs is behind; manage_session
// changes a session's name, model, effort and archived state. Neither cuts a
// turn or ends work in the background, neither touches its own session or
// another admin session, and every change, and every refusal of one, is in
// the admin trail.

import Foundation
import VisorProtocol

extension VisorServer {
    /// The least time between a start of an agent, by anyone, and a restart this way.
    static let adminRestartInterval: TimeInterval = 60
    /// Who does what these tools don't.
    static let ownerDoes = "The computer's owner can, in Visor."

    /// restart_agent of a session that may administer Visor: `session`, or
    /// `all_idle`.
    func answerAdminRestart(fields: [String: JSONValue], asker: SessionRecord) async -> (ok: Bool, text: String) {
        let answer: (ok: Bool, text: String)
        if fields["allIdle"]?.bool == true {
            guard fields["session"]?.string?.isEmpty ?? true else { return (false, "Give `session` or `all_idle`, not both.") }
            answer = restartAllIdle(asker)
        } else {
            let id = (fields["session"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return (false, "restart_agent needs `session`, from list_sessions, or `all_idle`: true.") }
            if let record = session(id), adminRestartRefusal(record, by: asker) == nil {
                answer = restartForAdmin(record, by: asker)
                    ? (true, "“\(record.displayName)” (\(id)) is restarting, on the same conversation in the same folder. It says so in the session.")
                    : (false, "“\(record.displayName)” (\(id))'s agent couldn't be started again: its session says why. \(Self.ownerDoes)")
            } else {
                answer = (false, session(id).flatMap { adminRestartRefusal($0, by: asker) }
                    ?? "No such session here: name it by its id, from list_sessions (sessions on this computer only).")
            }
        }
        auditTool("restart_agent", answer, by: asker)
        return answer
    }

    /// Why `record`'s agent isn't restarted at `asker`'s word now; nil when
    /// it may be.
    func adminRestartRefusal(_ record: SessionRecord, by asker: SessionRecord) -> String? {
        let name = "“\(record.displayName)”"
        if let why = othersOnly(record, asker) { return why }
        guard !record.info.archived, !record.info.ended else { return "\(name) is archived or ended: it has no agent to restart." }
        guard isDialIn(record) || isInContainer(record) else {
            return "\(name)'s agent runs neither under agent-wrapper on this computer nor in its container: it wasn't restarted. \(Self.ownerDoes)"
        }
        guard record.info.agentState == .running else {
            return "\(name)'s agent isn't running (\(record.info.agentState?.rawValue ?? "not known")): there is nothing to restart. \(Self.ownerDoes)"
        }
        if let why = workUnderWay(record) { return why }
        guard restartCutsNothing(record) else { return "\(name) isn't idle: try again once it is." }
        if let last = record.agentStarted, Date().timeIntervalSince(last) < Self.adminRestartInterval {
            return "\(name)'s agent was started less than a minute ago: try again in a minute."
        }
        return nil
    }

    /// Why `record` isn't `asker`'s to change: its own session, or another
    /// in the admin container.
    private func othersOnly(_ record: SessionRecord, _ asker: SessionRecord) -> String? {
        guard record !== asker else { return "This is for other sessions, never this session's own. \(Self.ownerDoes)" }
        guard record.move?.runsOn != PlacedContainer.admin.rawValue, adminPlacements.active(for: record.info.id) == nil else {
            return "“\(record.displayName)” is in the admin container: an admin session is changed by the owner alone, in Visor."
        }
        return nil
    }

    /// What `record` has under way or waiting that an end of its agent
    /// would cut; nil when nothing.
    private func workUnderWay(_ record: SessionRecord) -> String? {
        let name = "“\(record.displayName)”"
        guard record.info.pendingApproval == nil else { return "\(name) is waiting for the person's approval: try again once it's answered." }
        guard !record.info.busy, !Self.justSent(record) else { return "\(name) is working: try again once its turn has ended." }
        if hasBackground(record) {
            let runs = record.agentBackground
            return "\(name) has work in the background, which would end with its agent"
                + (runs.isEmpty ? "" : " (\(runs.prefix(3).joined(separator: ", ")))") + ": try again once it's done."
        }
        guard record.info.queued.isEmpty, !record.held else { return "\(name) has messages waiting for its agent: try again once they've gone over." }
        guard record.info.goal == nil else { return "\(name) is working toward a goal: try again once it's met or cleared." }
        return nil
    }

    /// Whether its next agent is on its way.
    private func restartForAdmin(_ record: SessionRecord, by asker: SessionRecord) -> Bool {
        let id = record.info.id
        wrapperMovesWaiting[id] = nil
        Self.log("\(record.info.title) (\(id)): its agent restarts, as admin session \(asker.info.id) asked (restart_agent)")
        broadcast(record.apply(.notice(Self.dated("Its agent was restarted by \(asker.displayName)."))), session: record)
        return resumeDriven(record, why: "restarting, as an admin session asked, the agent of")
    }

    // MARK: All idle ones

    /// Every idle agent restarted, one after another; the answer says which,
    /// and which not and why. How it went is told to `asker` once it's done.
    private func restartAllIdle(_ asker: SessionRecord) -> (ok: Bool, text: String) {
        guard !restartingAllIdle else { return (false, "All idle agents are being restarted already: it says how it went once it's done.") }
        var go: [String] = [], lines: [String] = []
        for record in sessions where record !== asker && !record.info.archived && !record.info.ended && record.info.agentState == .running {
            if let why = adminRestartRefusal(record, by: asker) {
                lines.append("Not restarted: " + why)
            } else {
                go.append(record.info.id)
                lines.append("To restart: “\(record.displayName)” (\(record.info.id))")
            }
        }
        guard !go.isEmpty else { return (false, "No idle agent to restart.\n" + lines.joined(separator: "\n")) }
        restartingAllIdle = true
        let session = asker.info.id, agent = asker.move?.agent
        Task { await self.restartEach(go, session: session, agent: agent) }
        return (true, "Restarting \(go.count) idle agent\(go.count == 1 ? "" : "s"), one after another. This session is told how it went.\n"
            + lines.joined(separator: "\n"))
    }

    /// Each looked at again as its turn comes; ended when the asker may no
    /// longer administer, or when two in a row don't come back.
    private func restartEach(_ ids: [String], session: String, agent: String?) async {
        defer { restartingAllIdle = false }
        var back = 0, lines: [String] = [], missing: [String] = []
        for (index, id) in ids.enumerated() {
            guard let asker = administrator(session: session, agent: agent) else {
                lines.append("Ended after \(index) of \(ids.count): the session that asked may no longer administer Visor.")
                break
            }
            guard let record = self.session(id) else { continue }
            if let why = adminRestartRefusal(record, by: asker) {
                lines.append("Not restarted: " + why)
                continue
            }
            if restartForAdmin(record, by: asker), await cameBack(record) {
                back += 1
                missing = []
            } else {
                missing.append("“\(record.displayName)” (\(id))")
                lines.append("Didn't come back (looked for \(Int(Self.adminRestartWait)) s): \(missing.last ?? id)")
            }
            guard missing.count < 2 else {
                let left = ids.count - index - 1
                lines.append("Stopped there, as two in a row didn't come back (\(missing.joined(separator: ", "))): \(left) left as they were.")
                break
            }
        }
        let said = "All idle agents: \(back) restarted and running again." + (lines.isEmpty ? "" : "\n" + lines.joined(separator: "\n"))
        guard let asker = self.session(session) else { return }
        auditTool("restart_agent", (true, said), by: asker)
        tellAdmin(asker, said)
    }

    /// Whether `record`'s new agent runs within `adminRestartWait`.
    private func cameBack(_ record: SessionRecord) async -> Bool {
        let deadline = Date().addingTimeInterval(Self.adminRestartWait)
        while record.info.agentState != .running {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: Self.adminRestartLook)
        }
        return true
    }

    // MARK: manage_session

    /// manage_session: `session`'s `name`, `model`, `effort` and `archived`,
    /// those given. All of it is checked first: refused, nothing changes.
    func answerManageSession(fields: [String: JSONValue], asker: SessionRecord) -> (ok: Bool, text: String) {
        let answer = managedSession(fields, asker)
        auditTool("manage_session", answer, by: asker)
        return answer
    }

    private func managedSession(_ fields: [String: JSONValue], _ asker: SessionRecord) -> (ok: Bool, text: String) {
        let id = (fields["session"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, let record = session(id) else {
            return (false, "No such session here: name it by its id, from list_sessions (sessions on this computer only).")
        }
        if let why = othersOnly(record, asker) { return (false, why) }
        var changes: [Envelope] = [], done: [String] = []
        func change(_ type: String, _ set: (inout Envelope) -> Void = { _ in }) {
            var envelope = Envelope(type: type)
            envelope.session = id
            set(&envelope)
            changes.append(envelope)
        }
        let name = "“\(record.displayName)”"
        for key in ["name", "model", "effort"] {
            if let given = fields[key], !given.isNull, given.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                return (false, "`\(key)` is some words.")
            }
        }
        func words(_ key: String) -> String? { fields[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let title = words("name") {
            guard title.count <= 60, !title.contains(where: \.isNewline) else { return (false, "A name is one line of at most 60 characters.") }
            change("rename") { $0.title = title }
            done.append("its name is “\(title)”")
        }
        if words("model") != nil || words("effort") != nil {
            guard fields["archived"]?.bool != true else {
                return (false, "Archive it, or change its model or effort, not both at once: a new effort can start its agent again.")
            }
            guard !record.info.archived else { return (false, "\(name) is archived: unarchive it before its model or effort is changed.") }
            // So it's always clear which turn ran on which.
            guard !record.info.busy, !Self.justSent(record) else {
                return (false, "\(name) is working: its model and effort can be changed once its turn has ended. Try again when it's idle.")
            }
            let catalog = catalog(for: record)
            let model = words("model") ?? record.info.model
            if let asked = words("model"), !catalog.models.contains(where: { $0.id == asked }) {
                return (false, "\(record.info.agent.title) has no model \(asked) here. It has: \(catalog.models.map(\.id).joined(separator: ", ")).")
            }
            if let effort = words("effort") {
                let efforts = catalog.model(matching: model)?.efforts ?? []
                guard efforts.contains(effort) else {
                    return (false, "That model takes no effort \(effort)." + (efforts.isEmpty ? "" : " It takes: \(efforts.joined(separator: ", ")).") )
                }
            }
            // A model that doesn't take the effort it has: both are said.
            if words("model") != nil, words("effort") == nil, let effort = record.info.effort,
               let efforts = catalog.model(matching: model)?.efforts, !efforts.isEmpty, !efforts.contains(effort) {
                return (false, "That model doesn't take the session's effort (\(effort)): give `effort` too, one of \(efforts.joined(separator: ", ")).")
            }
            if let why = refusalOfSettingsRestart(record, model: words("model"), effort: words("effort"), by: asker) { return (false, why) }
            change("settings") {
                $0.model = words("model")
                $0.effort = words("effort")
            }
            done.append([words("model").map { "its model is \($0)" }, words("effort").map { "its effort is \($0)" }].compactMap { $0 }.joined(separator: " and ")
                + " from its next turn")
        }
        if let given = fields["archived"], !given.isNull {
            guard let archived = given.bool else { return (false, "`archived` is true or false.") }
            guard archived != record.info.archived else { return (false, "\(name) is \(archived ? "archived" : "not archived") already.") }
            if archived {
                if let why = workUnderWay(record) { return (false, why) }
                if !record.wakeUps.isEmpty, fields["dropWakeUps"]?.bool != true {
                    let count = record.wakeUps.count
                    return (false, "\(name) has \(count) wake-up\(count == 1 ? "" : "s") set, which archiving would drop. "
                        + "Ask it first, or give `drop_wake_ups`: true.")
                }
            }
            change(archived ? "archive" : "unarchive")
            done.append(archived ? "it is archived, its agent ended" : "it is no longer archived")
        }
        guard !changes.isEmpty else { return (false, "Give what to change: `name`, `model`, `effort` or `archived`.") }
        for change in changes { perform(change, from: nil) }
        let text = "\(name) (\(id)): " + done.joined(separator: "; ") + "."
        Self.log("admin: \(text) By \(asker.info.title) (\(asker.info.id), manage_session)")
        return (true, text)
    }

    /// Why a new model or effort can't be set now, where it would start the
    /// agent again (performSettings): what a restart is refused for, a
    /// second within the minute and an agent the owner stopped included. Nil
    /// where the agent takes it as it runs.
    private func refusalOfSettingsRestart(_ record: SessionRecord, model: String?, effort: String?, by asker: SessionRecord) -> String? {
        let newEffort = effort != nil && effort != record.info.effort, newModel = model != nil && model != record.info.model
        let live = record.driven && (record.process as? HandingBackProcess)?.takesModelLive == true
        guard record.info.agent == .claude, newEffort || newModel && !live else { return nil }
        guard record.info.agentState != .stopped else {
            return "“\(record.displayName)”'s agent is stopped, and this would start it: change it once it runs again. \(Self.ownerDoes)"
        }
        return adminRestartRefusal(record, by: asker).map { "This would start the agent again. " + $0 }
    }

    /// A tool's call in the trail, its refusal too.
    private func auditTool(_ tool: String, _ answer: (ok: Bool, text: String), by asker: SessionRecord) {
        adminPlacements.record(AdminAuditEntry(at: Date().timeIntervalSince1970, event: .visorTool,
                                               request: adminPlacements.active(for: asker.info.id)?.id ?? "", session: asker.info.id,
                                               title: asker.info.title, by: Self.adminMoverLabel(asker),
                                               detail: "\(tool): " + (answer.ok ? "" : "not done: ") + answer.text))
    }
}

// A native session's agent moved onto the agent-wrapper this build ships
// (NativeWrappers.shippedVersion). A wrapper outlives the server
// (VisorServer+NativeDialIn), so an update leaves each session's agent
// under the wrapper it had until something else restarts it. One that dials
// in saying an older version than the shipped one (or none) is restarted
// onto it as Restart Agent restarts it (resumeDriven, then resumeNative):
// on the same conversation, in the same folder.
//
// - At once if it is idle (not working, running, nothing queued for it,
//   nothing in its background, which would end with its agent, nothing
//   handed to its agent since its wrapper last said it is idle),
//   once its wrapper has said what it is doing (its first state follows
//   its hello); otherwise as soon as its turn, or its background, has
//   ended with nothing queued. Never mid-turn, and never under a message
//   just handed over. Its background is waited for three hours at most:
//   then the move ends it, and the next agent is told what it lost.
// - A stopped session stays stopped (it starts on the shipped wrapper); an
//   archived one is left alone.
// - Once per session for each shipped version: a wrapper that still says an
//   older one after the move isn't moved again and again.
// - The Sessions container's sessions are left as they are: their wrapper
//   is the Linux one in the container's tools folder, a folder of its own
//   for each version of Visor (Containers/tools/<version>), staged and
//   shared when the container boots (ContainerEngine+Boot), never replaced
//   in place. Restarting the agent alone doesn't change it; an update,
//   whose new server boots the container again, does. list_sessions
//   shows their wrappers all the same.
//
// restart_agent (Visor's MCP tool) restarts another session's agent the
// same way at an agent's ask: a native one whose wrapper is behind, and a
// native or Sessions container one whose agent's program (claude, codex)
// has been replaced since its agent started (AgentBinary: an upgrade in
// place). Refused, with why, for one that isn't ready, and never twice for
// a session within `wrapperMoveInterval` of its last move, by either. A
// replaced program alone never restarts an agent by itself.

import Foundation
import VisorProtocol
import VisorSystem

extension VisorServer {
    /// How long after a session's agent moved onto the shipped wrapper
    /// restart_agent refuses to move it again.
    static let wrapperMoveInterval: TimeInterval = 600
    /// How long a wrapper that said hello has to say what it is doing
    /// before its move waits for its turn to end instead.
    static let wrapperStateWait: Duration = .seconds(30)

    /// A dial-in session's wrapper said hello (takeDriven): if it is older
    /// than the shipped one, its agent moves once it is idle.
    func wrapperSaidHello(_ record: SessionRecord) {
        guard isDialIn(record), !record.info.archived else { return }
        let id = record.info.id
        Task { [weak self] in
            guard let self, let shipped = await self.nativeWrappers.shippedVersion(), let record = self.session(id),
                  self.wantsWrapperMove(record, shipped: shipped), self.wrapperMovesWaiting[id] == nil else { return }
            self.wrapperMovesWaiting[id] = .now
            let until = ContinuousClock.now + Self.wrapperStateWait
            while !Self.stateTold(record), ContinuousClock.now < until { try? await Task.sleep(for: .milliseconds(100)) }
            self.moveWrapperIfIdle(record)
            // Held by its background alone, it goes ahead then.
            self.lookAtWrapperMove(record, after: self.wrapperMoveWaitsForBackground)
        }
    }

    private func lookAtWrapperMove(_ record: SessionRecord, after pause: Duration) {
        guard wrapperMovesWaiting[record.info.id] != nil else { return }
        Task { [weak self, weak record] in
            try? await Task.sleep(for: pause)
            guard let self, let record else { return }
            self.moveWrapperIfIdle(record)
        }
    }

    /// A session waiting to move whose turn has ended (or whose wrapper
    /// said it is idle): moved now if nothing else waits for it.
    func moveWrapperIfIdle(_ record: SessionRecord) {
        let id = record.info.id
        guard let since = wrapperMovesWaiting[id], let shipped = nativeWrappers.knownShippedVersion else { return }
        guard wantsWrapperMove(record, shipped: shipped) else {
            wrapperMovesWaiting[id] = nil
            return
        }
        let waits = ContinuousClock.now - since < wrapperMoveWaitsForBackground
        guard idleForWrapperMove(record), waits ? !hasBackground(record) : !hasYetToHear(record) else { return }
        moveWrapper(record, to: shipped, by: nil)
    }

    /// What a session waiting to move had in the background has ended: looked
    /// at again once its agent has had the time to hear of it.
    func moveWrapperOnceHeard(_ record: SessionRecord) {
        if record.backgroundEndedAt != nil { lookAtWrapperMove(record, after: backgroundHeardWithin) }
    }

    /// Whether `record`'s agent should move onto `shipped` by itself: a
    /// live native session under agent-wrapper on this computer, whose
    /// wrapper is older, not moved for this version already.
    func wantsWrapperMove(_ record: SessionRecord, shipped: String) -> Bool {
        isDialIn(record) && record.info.placement == .host && !record.info.archived
            && NativeWrappers.isOlder(record.info.wrapperVersion, than: shipped) && wrapperMoves[record.info.id]?.version != shipped
    }

    /// Whether `record` can move now: its wrapper running and connected,
    /// having said it isn't working, its agent running, nothing queued or
    /// held for it, nothing asked of the person.
    private func idleForWrapperMove(_ record: SessionRecord) -> Bool {
        restartCutsNoTurn(record) && record.info.queued.isEmpty && nativeWrappers.runs(session: record.info.id) && Self.stateTold(record)
            && !Self.justSent(record)
    }

    /// Whether something went over to `record`'s agent after its wrapper
    /// last said its turn is idle, or without its wrapper having said a
    /// turn began since (an idle report it made before it had the message
    /// arrives after the message went): that message may not have begun
    /// its turn yet, so the session counts as working.
    static func justSent(_ record: SessionRecord) -> Bool {
        guard let sent = record.handedOver else { return false }
        let process = record.process as? HandingBackProcess
        guard let idle = process?.idleSaidAt, let turn = process?.turnSaidAt else { return true }
        return sent > idle || sent > turn
    }

    /// Whether `record`'s wrapper has said what it is doing since it
    /// connected (a process that doesn't say: yes).
    private static func stateTold(_ record: SessionRecord) -> Bool {
        (record.process as? HandingBackProcess)?.stateTold ?? true
    }

    /// `record`'s agent restarted onto the shipped wrapper, `shipped`, as
    /// Restart Agent does, with a notice saying so (and who asked, if a
    /// session did).
    private func moveWrapper(_ record: SessionRecord, to shipped: String, by caller: SessionRecord?) {
        let id = record.info.id
        wrapperMovesWaiting[id] = nil
        wrapperMoves[id] = (shipped, Date())
        let was = record.info.wrapperVersion.map { "was \($0)" } ?? "was one that didn't say its version"
        let words = if let caller {
            "Its agent was moved to agent-wrapper \(shipped) (\(was)) by \(caller.displayName)."
        } else {
            "Its agent moved to agent-wrapper \(shipped) (\(was))."
        }
        let asked = caller.map { ", as session \($0.info.id) asked (restart_agent)" } ?? ""
        Self.log("\(record.info.title) (\(id)): its agent moves to agent-wrapper \(shipped) (\(was))\(asked)")
        broadcast(record.apply(.notice(Self.dated(words))), session: record)
        resumeDriven(record, why: "moving onto agent-wrapper \(shipped) the agent of")
    }

    /// What list_sessions adds to a session's line for its wrapper:
    /// "; agent-wrapper 0.19.0 (behind: 0.20.0 ships)", or without the
    /// part in brackets when it's the shipped one (or which is shipped
    /// isn't known); nothing for a session whose wrapper said no version.
    static func wrapperLine(_ version: String?, shipped: String?) -> String {
        guard let version, !version.isEmpty else { return "" }
        guard let shipped, NativeWrappers.isOlder(version, than: shipped) else { return "; agent-wrapper \(version)" }
        return "; agent-wrapper \(version) (behind: \(shipped) ships)"
    }

    // MARK: - restart_agent

    /// restart_agent: another session's agent restarted at `caller`'s ask,
    /// onto the shipped wrapper (a native session's, when its wrapper is
    /// older) and the agent's program as it's installed now (when it has
    /// been replaced since the agent started), or refused with why and
    /// nothing changed.
    func restartAgentAsked(_ envelope: Envelope, caller: SessionRecord) async -> Envelope {
        var reply = Envelope(type: "agent_result")
        reply.id = envelope.id
        let shipped = await nativeWrappers.shippedVersion()
        let target = (envelope.session ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var installed: AgentBinary?
        if !target.isEmpty, let record = session(target) { installed = await installedAgentBinary(of: record) }
        switch restartCheck(of: target, by: caller, shipped: shipped, installed: installed) {
        case .refused(let why):
            reply.error = why
        case .allowed(let record, let reason):
            let onto = reason.described(record.info.agent, was: record.info.wrapperVersion)
            restart(record, for: reason, shipped: shipped, by: caller)
            reply.text = "“\(record.displayName)” (\(record.info.id)) is restarting onto \(onto), on the same conversation in the same "
                + "folder. It says so in the session."
        }
        return reply
    }

    /// The agent's program (claude, codex) as it's installed now for
    /// `record`: on this computer, the file its tool resolves to; in a
    /// container, what the program says there. Nil where it can't be told.
    func installedAgentBinary(of record: SessionRecord) async -> AgentBinary? {
        if isDialIn(record) { return ToolPath.resolve(Self.agentTool(record.info.agent)).flatMap(AgentBinary.read) }
        guard let placed = container(of: record), let box = engine(for: placed) else { return nil }
        return await Self.containerAgentBinary(record.info.agent, in: box)
    }

    /// The agent's program as `box` has it: the version `<tool> --version`
    /// says there (no file of the container's is seen here). Nil when it
    /// can't be run or says none.
    static func containerAgentBinary(_ kind: AgentKind, in box: any SessionsContainer) async -> AgentBinary? {
        // Antigravity's is on Sessions, not on the image's PATH.
        let program = kind == .antigravity ? box.sharedFolders.first.map(containerAntigravityProgram) : nil
        let command = ContainerCommand(arguments: [program ?? agentTool(kind), "--version"], limit: .seconds(30),
                                       answered: { AgentBinary.version(printed: $0) != nil })
        guard let output = try? await box.run(command), let version = AgentBinary.version(printed: output.text) else { return nil }
        return AgentBinary(version: version)
    }

    /// The program an agent of `kind` runs.
    static func agentTool(_ kind: AgentKind) -> String { kind.startable ? kind.tool : "claude" }

    /// `record`'s agent restarted for `reason`, as Restart Agent does, with
    /// a notice saying onto what and who asked. One whose wrapper alone is
    /// behind says so as the server's own move does.
    private func restart(_ record: SessionRecord, for reason: RestartReason, shipped: String?, by caller: SessionRecord) {
        if reason.binary == nil, let wrapper = reason.wrapper { return moveWrapper(record, to: wrapper, by: caller) }
        let id = record.info.id
        wrapperMovesWaiting[id] = nil
        wrapperMoves[id] = (reason.wrapper ?? shipped ?? "", Date())
        let onto = reason.described(record.info.agent, was: record.info.wrapperVersion)
        Self.log("\(record.info.title) (\(id)): its agent restarts onto \(onto), as session \(caller.info.id) asked (restart_agent)")
        broadcast(record.apply(.notice(Self.dated("Its agent was restarted onto \(onto) by \(caller.displayName)."))), session: record)
        resumeDriven(record, why: "restarting, as restart_agent asked, the agent of")
    }

    /// The session restart_agent may restart, and for what, or why not.
    private func restartCheck(of target: String, by caller: SessionRecord, shipped: String?, installed: AgentBinary?) -> WrapperMoveCheck {
        guard !target.isEmpty, let record = session(target), !record.info.ended else {
            return .refused("No such session here: name it by its id, from list_sessions (sessions on this computer only).")
        }
        let name = "“\(record.displayName)”"
        let tool = Self.agentTool(record.info.agent)
        guard record !== caller else { return .refused("restart_agent restarts another session's agent, never this session's own.") }
        guard !record.info.archived else { return .refused("\(name) is archived: nothing was restarted.") }
        // The admin container's sessions act with the owner's rights: their
        // agents are the owner's to restart, never another session's.
        guard record.move?.runsOn != PlacedContainer.admin.rawValue else {
            return .refused("\(name) is in the admin container: an admin-container session's agent is the owner's to restart, so nothing was restarted.")
        }
        let inContainer = isInContainer(record)
        guard record.info.placement == .host || inContainer else {
            return .refused("\(name) doesn't run on this computer itself or in its container (it is on a runner): restart_agent restarts "
                + "only sessions on this computer.")
        }
        guard isDialIn(record) || inContainer else {
            return .refused("\(name)'s agent doesn't run under agent-wrapper now: it starts on the shipped one when it next starts.")
        }
        // A native session's wrapper, behind the shipped one; the
        // container's wrapper is its own, which an update brings.
        var reason = RestartReason()
        if isDialIn(record), let shipped, NativeWrappers.isOlder(record.info.wrapperVersion, than: shipped) { reason.wrapper = shipped }
        if let started = record.move?.agentBinary, let installed, started.replaced(by: installed) { reason.binary = (started, installed) }
        guard reason.wrapper != nil || reason.binary != nil else {
            let known = record.move?.agentBinary != nil && installed != nil
            let program = known ? "the installed \(tool)" : "the \(tool) it started with, as far as is known here"
            if isDialIn(record), shipped == nil {
                return .refused("Which agent-wrapper this Visor ships isn't known here, and \(name)'s agent runs \(program): nothing was "
                    + "restarted.")
            }
            let wrapper = inContainer ? "its container's wrapper" : "the shipped wrapper"
            return .refused("\(name) already runs \(wrapper) and \(program): nothing was restarted.")
        }
        switch record.info.agentState {
        case .stopped:
            return .refused("\(name)'s agent is stopped: it starts on the shipped agent-wrapper and the installed \(tool) when it's started.")
        case .starting, .stopping:
            return .refused("\(name)'s agent is \(record.info.agentState == .starting ? "starting" : "stopping"): try again once it runs.")
        case .running:
            break
        default:
            return .refused("\(name)'s agent isn't running: try again once it runs.")
        }
        // Its prompt would go with its agent.
        guard record.info.pendingApproval == nil else {
            return .refused("\(name) is waiting for the person's approval: try again once it's answered.")
        }
        guard !record.info.busy else { return .refused("\(name) is working: try again once its turn has ended.") }
        guard !Self.justSent(record) else { return .refused("\(name): it was just sent a message: try again when its turn ends.") }
        guard !hasBackground(record) else {
            let runs = record.agentBackground
            let what = runs.isEmpty ? "something that has only just ended" : runs.prefix(3).joined(separator: ", ") + (runs.count > 3 ? " and \(runs.count - 3) more" : "")
            return .refused("\(name) has work in the background, which would end with its agent (\(what)): try again once it's done.")
        }
        guard record.info.queued.isEmpty, !record.held else {
            return .refused("\(name) has messages waiting for its agent: try again once they've gone over.")
        }
        if let last = wrapperMoves[record.info.id], Date().timeIntervalSince(last.at) < Self.wrapperMoveInterval {
            let minutes = max(1, Int((Self.wrapperMoveInterval - Date().timeIntervalSince(last.at)) / 60 + 0.5))
            return .refused("\(name)'s agent was restarted (or moved to the shipped agent-wrapper) less than "
                + "\(Int(Self.wrapperMoveInterval / 60)) minutes ago: try again in about \(minutes) minutes.")
        }
        return .allowed(record, reason)
    }
}

/// What restart_agent restarts a session's agent for: the shipped wrapper
/// its own is behind, and the agent's program replaced since it started.
private struct RestartReason {
    var wrapper: String?
    var binary: (started: AgentBinary, installed: AgentBinary)?

    /// "agent-wrapper 0.20.0 (was 0.19.0) and Claude Code 2.1.356 (was
    /// 2.1.325)", as much of it as holds.
    func described(_ kind: AgentKind, was wrapperWas: String? = nil) -> String {
        var parts: [String] = []
        if let wrapper { parts.append("agent-wrapper \(wrapper) (was \(wrapperWas ?? "one that didn't say its version"))") }
        if let binary {
            if let now = binary.installed.version {
                parts.append("\(kind.title) \(now)" + (binary.started.version.map { " (was \($0))" } ?? ""))
            } else {
                parts.append("the installed \(kind.title) (replaced since its agent started)")
            }
        }
        return parts.joined(separator: " and ")
    }
}

/// Whether restart_agent may move a session's agent: the session, or why
/// not.
private enum WrapperMoveCheck {
    case allowed(SessionRecord, RestartReason)
    case refused(String)
}

// A native session's agent moved onto the agent-wrapper this build ships
// (NativeWrappers.shippedVersion). A wrapper outlives the server
// (VisorServer+NativeDialIn), so an update leaves each session's agent
// under the wrapper it had until something else restarts it. One that dials
// in saying an older version than the shipped one (or none) is restarted
// onto it as Restart Agent restarts it (resumeDriven, then resumeNative):
// on the same conversation, in the same folder.
//
// - At once if it is idle (not working, running, nothing queued for it,
//   nothing handed to its agent since its wrapper last said it is idle),
//   once its wrapper has said what it is doing (its first state follows
//   its hello); otherwise as soon as its turn has ended with nothing
//   queued. Never mid-turn, and never under a message just handed over.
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
// restart_agent (Visor's MCP tool) moves another session's agent the same
// way at an agent's ask: refused, with why, for one that isn't ready to
// move, and never twice for a session within `wrapperMoveInterval` of its
// last move, by either.

import Foundation
import VisorProtocol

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
                  self.wantsWrapperMove(record, shipped: shipped), !self.wrapperMovesWaiting.contains(id) else { return }
            self.wrapperMovesWaiting.insert(id)
            let until = ContinuousClock.now + Self.wrapperStateWait
            while !Self.stateTold(record), ContinuousClock.now < until { try? await Task.sleep(for: .milliseconds(100)) }
            self.moveWrapperIfIdle(record)
        }
    }

    /// A session waiting to move whose turn has ended (or whose wrapper
    /// said it is idle): moved now if nothing else waits for it.
    func moveWrapperIfIdle(_ record: SessionRecord) {
        let id = record.info.id
        guard wrapperMovesWaiting.contains(id), let shipped = nativeWrappers.knownShippedVersion else { return }
        guard wantsWrapperMove(record, shipped: shipped) else {
            wrapperMovesWaiting.remove(id)
            return
        }
        guard idleForWrapperMove(record) else { return }
        moveWrapper(record, to: shipped, by: nil)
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
        !record.info.busy && record.info.agentState == .running && record.info.queued.isEmpty && !record.held
            && record.info.pendingApproval == nil && nativeWrappers.runs(session: record.info.id) && Self.stateTold(record)
            && !Self.justSent(record)
    }

    /// Whether something went over to `record`'s agent after its wrapper
    /// last said its turn is idle, or without its wrapper having said a
    /// turn began since (an idle report it made before it had the message
    /// arrives after the message went): that message may not have begun
    /// its turn yet, so the session counts as working.
    private static func justSent(_ record: SessionRecord) -> Bool {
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
        wrapperMovesWaiting.remove(id)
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

    /// restart_agent: another session on this computer moved onto the
    /// shipped wrapper at `caller`'s ask, or refused with why and nothing
    /// changed.
    func restartAgentAsked(_ envelope: Envelope, caller: SessionRecord) async -> Envelope {
        var reply = Envelope(type: "agent_result")
        reply.id = envelope.id
        let shipped = await nativeWrappers.shippedVersion()
        switch wrapperMoveCheck(of: envelope.session ?? "", by: caller, shipped: shipped) {
        case .refused(let why):
            reply.error = why
        case .allowed(let record):
            let was = record.info.wrapperVersion ?? "a version it didn't say"
            moveWrapper(record, to: shipped ?? "", by: caller)
            reply.text = "“\(record.displayName)” (\(record.info.id)) is moving to agent-wrapper \(shipped ?? "") (from \(was)), "
                + "on the same conversation in the same folder. It says so in the session."
        }
        return reply
    }

    /// The session restart_agent may move, or why not.
    private func wrapperMoveCheck(of target: String, by caller: SessionRecord, shipped: String?) -> WrapperMoveCheck {
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, let record = session(target), !record.info.ended else {
            return .refused("No such session here: name it by its id, from list_sessions (sessions on this computer only).")
        }
        let name = "“\(record.displayName)”"
        guard record !== caller else { return .refused("restart_agent moves another session's agent, never this session's own.") }
        guard !record.info.archived else { return .refused("\(name) is archived: nothing was moved.") }
        guard record.info.placement == .host else {
            return .refused("\(name) doesn't run on this computer itself (it is in a container or on a runner): restart_agent moves only "
                + "sessions on this computer.")
        }
        guard isDialIn(record) else {
            return .refused("\(name)'s agent doesn't run under agent-wrapper now: it starts on the shipped one when it next starts.")
        }
        guard let shipped else { return .refused("Which agent-wrapper this Visor ships isn't known here, so nothing was moved.") }
        guard NativeWrappers.isOlder(record.info.wrapperVersion, than: shipped) else {
            return .refused("\(name)'s agent runs under agent-wrapper \(record.info.wrapperVersion ?? shipped) already, the version "
                + "this Visor ships (\(shipped)).")
        }
        switch record.info.agentState {
        case .stopped:
            return .refused("\(name)'s agent is stopped: it starts on the shipped agent-wrapper when it's started.")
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
        guard record.info.queued.isEmpty, !record.held else {
            return .refused("\(name) has messages waiting for its agent: try again once they've gone over.")
        }
        if let last = wrapperMoves[record.info.id], Date().timeIntervalSince(last.at) < Self.wrapperMoveInterval {
            let minutes = max(1, Int((Self.wrapperMoveInterval - Date().timeIntervalSince(last.at)) / 60 + 0.5))
            return .refused("\(name)'s agent was moved to agent-wrapper \(last.version) less than "
                + "\(Int(Self.wrapperMoveInterval / 60)) minutes ago: try again in about \(minutes) minutes.")
        }
        return .allowed(record)
    }
}

/// Whether restart_agent may move a session's agent: the session, or why
/// not.
private enum WrapperMoveCheck {
    case allowed(SessionRecord)
    case refused(String)
}

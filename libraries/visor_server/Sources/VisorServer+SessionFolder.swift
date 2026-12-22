// A session given another working directory from its inspector (`POST
// /api/sessions/<id>/folder {path}`): its agent ended, its own files moved
// to the new folder's keeping (FolderMove), its record given the folder and
// kept, and its agent started again there on the same conversation, under
// agent-wrapper as every native agent is (VisorServer+NativeDialIn).
//
// Only a session on this computer (SessionPlacement.host) moves: one in the
// Sessions container always runs from its own folder in the Sessions
// directory, and a runner's is the runner's. Refused too, with nothing
// changed, while its turn isn't idle, while its agent is starting or
// stopping, while it's archived, during an update's watch
// (RelaunchWatchLock), and for a folder that isn't one it can be given
// (FolderMove.checkFolder). A move that fails before its transcript has
// moved changes nothing, and its agent comes back where it was; once the
// transcript has moved, the move is made, and what couldn't be copied (the
// memory, the `.claude.json` entry) comes back as warnings, logged and
// answered with the session.

import Foundation
import VisorAgent
import VisorProtocol
import VisorSystem

extension VisorServer {
    /// Why the session can't be given another folder now, or nil.
    func folderChangeRefused(_ record: SessionRecord) -> String? {
        let name = "“\(record.displayName)”"
        if record.info.archived { return "\(name) is archived: unarchive it first." }
        switch record.info.placement ?? .host {
        case .host: break
        case .container:
            return "\(name) runs from its own folder in the Sessions directory: a container session's folder doesn't change."
        case .runner: return "\(name)'s agent runs on a runner: move it back to this computer first."
        }
        if let watched = relaunchWatched() { return watched }
        if record.info.busy || !record.currentTurn.isIdle {
            return "\(name) is working: wait for it to finish, then change its folder."
        }
        if record.held || record.info.agentState == .starting || record.info.agentState == .stopping {
            return "\(name)'s agent is starting or stopping: wait for it to finish, then change its folder."
        }
        return nil
    }

    /// Gives the session `path` for its working directory: its agent ended
    /// (stopping meanwhile; what is said waits), its conversation and what
    /// goes with it moved (FolderMove), its record given the folder and
    /// kept, and its agent made again there on the same conversation,
    /// started unless it was stopped. What went wrong (`problem`), or nil
    /// once it's there, with what couldn't be copied (`warnings`). A move
    /// that fails before its transcript has moved leaves the session where
    /// it was, its agent back there.
    func moveFolder(_ record: SessionRecord, to path: String) async -> (problem: String?, warnings: [String]) {
        if let refusal = folderChangeRefused(record) { return (refusal, []) }
        let from = record.info.cwd
        let folder: String
        do { folder = try FolderMove.checkFolder(path, from: from) } catch {
            return (Self.folderProblem(error), [])
        }
        let id = record.info.id
        let stopped = record.info.agentState == .stopped
        // The conversation it carries on: the one its wrapper last said.
        let resume = isDialIn(record) ? nativeConversation(of: record) : (record.process.resumeID ?? "")
        Self.log("moving \(record.info.title) (\(id)) from \(from) to \(folder): ending its agent")
        setAgentState(record, .stopping)
        record.held = true
        record.restartWhenIdle = false
        if isDialIn(record) {
            // Its wrapper told to stop and waited for; the session idle
            // here again on the same conversation, as before its agent
            // first dialled in.
            await leaveDialInWhenEnded(record)
        } else {
            let old = record.process
            record.replaceProcess(makeProcess(record.info, resume: resume.isEmpty ? nil : resume))
            await old.end(within: .seconds(3))
            noteAgentWent(record)
        }
        // Ended or archived while its agent went: nothing more to do.
        guard sessions.contains(where: { $0 === record }), !record.info.archived else {
            Self.log("moving \(record.info.title) (\(id)): it ended or was archived meanwhile; not moved")
            release(record)
            return ("“\(record.displayName)” ended or was archived meanwhile: its folder is as it was.", [])
        }
        let move = FolderMove.onThisComputer(target: folder)
        let info = record.info
        let outcome: FolderMove.Outcome
        do {
            // Off the main actor: memory copied file by file can take a moment.
            let (planned, applied) = try await Task.detached {
                let plan = try move.plan(info, resumeID: resume)
                return (FolderMove.describe(plan), try move.apply(plan))
            }.value
            outcome = applied
            for line in planned + outcome.done { Self.log("moving \(info.title) (\(id)): \(line.trimmingCharacters(in: .whitespaces))") }
            for warning in outcome.warnings { Self.log("moving \(info.title) (\(id)), a warning: \(warning)") }
        } catch {
            let said = Self.folderProblem(error)
            Self.log("moving \(info.title) (\(id)) to \(folder) failed, resuming it in \(from): \(said)")
            // Thrown before its transcript moved: nothing changed, so its
            // agent is made again where it was, its conversation there.
            resumeAfterFolderChange(record, resume: resume, stopped: stopped)
            return ("Its folder wasn't changed: \(said)", [])
        }
        // Its transcript is in the new folder's project: the move is made.
        record.info = FolderMove.moved(record.info, to: folder)
        Self.log("moved \(record.info.title) (\(id)) to \(folder): its record kept, resuming its agent there")
        resumeAfterFolderChange(record, resume: resume, stopped: stopped)
        return (nil, outcome.warnings)
    }

    /// A move's error in words for the person: FolderMoveError's own, or
    /// the system's.
    static func folderProblem(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// The session's agent made again in its folder as the record has it
    /// now, on the conversation `resume`, and started (under agent-wrapper,
    /// where native agents dial in) unless it was stopped; its file
    /// followed where it is now, what waited goes over, and the record kept.
    private func resumeAfterFolderChange(_ record: SessionRecord, resume: String, stopped: Bool) {
        record.replaceProcess(makeProcess(record.info, resume: resume.isEmpty ? nil : resume))
        record.followFile()
        if stopped {
            setAgentState(record, .stopped)
        } else {
            launchAgent(record)
        }
        release(record)
        saveArchiveNow()
        broadcastSessions()
    }

    /// `POST /api/sessions/<id>/folder {path}`: the session, once its agent
    /// has started in its new folder, with `warnings` for what couldn't be
    /// copied there (the move made all the same). 404 for no such session; 409 with
    /// `error` while it can't move (placed in a container or on a runner,
    /// mid-turn, starting or stopping, archived, an update's watch); 400 for
    /// a folder it can't be given, or a move that failed (its agent back
    /// where it was).
    func restMoveFolder(_ call: RESTCall) async -> HTTPResponse {
        guard let record = session(call.parts[1]) else { return HTTPResponse(404, Envelope.error("No such session.").encoded()) }
        guard let path = call.body.path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return HTTPResponse(400, Envelope.error("A folder is required.").encoded())
        }
        if let refusal = folderChangeRefused(record) { return HTTPResponse(409, Envelope.error(refusal).encoded()) }
        let moved = await moveFolder(record, to: path)
        if let problem = moved.problem { return HTTPResponse(400, Envelope.error(problem).encoded()) }
        var answer = Envelope.sessions([record.info])
        if !moved.warnings.isEmpty { answer.warnings = moved.warnings }
        return .json(answer.encoded())
    }
}

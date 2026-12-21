// The update from a build that still ran agents itself (the old host path:
// the server's own Claude and Codex adapters, each agent under
// visor-agent-host or on the server's pipes). A session written down with
// such an agent (its `agentPID`, or its `host`) is moved onto agent-wrapper
// at this launch, once:
//
// - an idle one's old agent is ended (if it still runs, and is still the
//   agent it was: endOrphan), and its session started under agent-wrapper
//   on its conversation;
// - a busy one's old agent is left to end its turn (its log says when, or
//   it goes; at most `hostPathTurnLimit`), then ended, and its session
//   started the same way; a turn its agent didn't end is carried on, as
//   after any restart (resumeNudge).
//
// A busy one shows working meanwhile, with a notice saying why. The log
// says what became of each old agent: ended only when it was.
//
// Until then what is said to the session waits (`held`), and its row keeps
// the old agent's pid and host, so a launch that goes before it's done
// does it again. Then they are cleared.

import Foundation
import VisorAgent
import VisorProtocol

extension VisorServer {
    /// The longest an old agent's turn is waited for before it is ended.
    static var hostPathTurnLimit: Duration = .seconds(30 * 60)
    /// How often its turn's end is looked for.
    static var hostPathTurnPoll: Duration = .seconds(2)
    /// How long a session moved off the host path waits for the driver to
    /// serve this server (it may come just after the sessions are read)
    /// before its agent is left to start with its next message.
    static var hostPathDriverWait: Duration = .seconds(30)

    /// `record`, read with an agent an earlier build ran on the host path,
    /// moved onto agent-wrapper: `owed` when that agent was in a turn.
    func moveOffHostPath(_ record: SessionRecord, owed: Bool) async {
        guard let left = record.hostPathAgent else { return }
        let resume = record.process.resumeID
        var ended = !owed
        if owed, let pid = left.pid {
            // Shown working while its old agent finishes its turn.
            let notice = Self.dated("Finishing the turn it was in before the update, then moving to agent-wrapper.")
            let waits = !record.info.archived
            if waits {
                record.info.busy = true
                record.notice = notice
                broadcastSessions()
            }
            ended = await Self.waitForHostPathTurn(pid: pid, agent: record.info.agent, resume: resume, cwd: record.info.cwd,
                                                   within: Self.hostPathTurnLimit, every: Self.hostPathTurnPoll)
            if waits {
                record.info.busy = false
                if record.notice == notice { record.notice = nil }
                broadcastSessions()
            }
        }
        var end: OrphanEnd?
        if let pid = left.pid { end = await Self.endOrphan(pid: pid, resume: resume, cwd: record.info.cwd) }
        record.hostPathAgent = nil
        record.interrupted = !ended && !record.info.archived
        Self.log("\(record.info.title) (\(record.info.id)): its agent on the old host path "
            + (left.pid.map { "(pid \($0)) \(end?.said ?? "")" } ?? "had no pid written down")
            + "; its agent runs under agent-wrapper from now"
            + (record.interrupted ? ", carrying on the turn it cut short" : ""))
        saveArchiveNow()
        release(record)
        guard !record.info.archived, record.info.agent.startable, record.info.agentState != .stopped else { return }
        // The driver may serve this server only just after its sessions
        // were read.
        let until = ContinuousClock.now + Self.hostPathDriverWait
        while !dialsInNatively, ContinuousClock.now < until { try? await Task.sleep(for: .milliseconds(200)) }
        guard dialsInNatively else {
            Self.log("\(record.info.title) (\(record.info.id)): no driver or agent-wrapper here yet; its agent starts with its next message")
            return
        }
        if record.interrupted {
            record.interrupted = false
            deliver(Self.resumeNudge, to: record, origin: .system)
        } else if !record.driven, !record.info.busy {
            _ = startsNativeAgent(record)
        }
        broadcastSessions()
    }

    /// Waits for an old agent's turn to end: true once its log says it
    /// did, false if the agent went first (or its pid is no longer that
    /// agent's, or can't be told: oldAgent, on each poll) or `limit`
    /// passed.
    @concurrent
    static func waitForHostPathTurn(pid: Int32, agent: AgentKind, resume: String?, cwd: String,
                                    within limit: Duration, every poll: Duration) async -> Bool {
        let until = ContinuousClock.now + limit
        while ContinuousClock.now < until {
            // Still that agent, not a pid since given to another process
            // (which would hold the session the whole wait). One that
            // can't be told isn't waited for: endOrphan says why.
            guard await oldAgent(pid: pid, resume: resume, cwd: cwd) == .agent else { return false }
            if let resume, let log = AgentLog.locate(agent: agent, id: resume, cwd: cwd), turnEnded(log.url, agent: agent) { return true }
            try? await Task.sleep(for: poll)
        }
        return false
    }

    /// Whether an agent's log ends with its turn's end: Claude's last
    /// message the assistant's, stopped at the end of its turn (not for a
    /// tool); Codex's last turn event its completion (or abort). Read from
    /// the file's last 64 KB.
    nonisolated static func turnEnded(_ log: URL, agent: AgentKind) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let window: UInt64 = 64 * 1024
        let start = size > window ? size - window : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return false }
        let lines = data.split(separator: 0x0A).dropFirst(start > 0 ? 1 : 0)
        for line in lines.reversed() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if agent == .codex {
                guard object["type"] as? String == "event_msg", let kind = (object["payload"] as? [String: Any])?["type"] as? String else { continue }
                switch kind {
                case "task_complete", "turn_aborted": return true
                case "task_started", "user_message": return false
                default: continue
                }
            }
            switch object["type"] as? String {
            case "assistant": return (object["message"] as? [String: Any])?["stop_reason"] as? String == "end_turn"
            case "user": return false
            default: continue
            }
        }
        return false
    }

    /// What the old host path left in the agents' folder (`hosts/`) and
    /// the sockets' folder, which nothing reads any more, removed at the
    /// server's start: each session's token file (`hosts/<session>/token`,
    /// and its folder once empty) and the hosts' sockets (`h-*.sock` where
    /// the binary places them, any `.sock` but the driver's in `hosts/`).
    /// hosts.log is left, and the driver's socket.
    func retireHostFiles() {
        let manager = FileManager.default
        let folder = AgentChildren.folder
        for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let item = folder.appendingPathComponent(name)
            var isFolder: ObjCBool = false
            guard manager.fileExists(atPath: item.path, isDirectory: &isFolder) else { continue }
            if isFolder.boolValue {
                let token = item.appendingPathComponent("token", isDirectory: false)
                var tokenIsFolder: ObjCBool = false
                if manager.fileExists(atPath: token.path, isDirectory: &tokenIsFolder), !tokenIsFolder.boolValue { try? manager.removeItem(at: token) }
                if let left = try? manager.contentsOfDirectory(atPath: item.path), left.isEmpty { try? manager.removeItem(at: item) }
            } else if Self.isHostSocket(name, placed: false) {
                try? manager.removeItem(at: item)
            }
        }
        let sockets = AgentChildren.socketFolder()
        guard sockets.standardizedFileURL.path != folder.standardizedFileURL.path else { return }
        let placed = AgentChildren.shortSocketNames()
        for name in (try? manager.contentsOfDirectory(atPath: sockets.path)) ?? [] where Self.isHostSocket(name, placed: placed) {
            try? manager.removeItem(at: sockets.appendingPathComponent(name))
        }
    }

    /// Whether `name` is an agent host's socket: `h-<8 hex>.sock` where the
    /// binary places them, else any socket but the driver's.
    nonisolated static func isHostSocket(_ name: String, placed: Bool) -> Bool {
        guard name.hasSuffix(".sock"), name != "driver.sock", name != "d.sock" else { return false }
        return !placed || (name.hasPrefix("h-") && name.count == "h-00000000.sock".count)
    }
}

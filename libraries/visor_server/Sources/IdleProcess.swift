// A native session's process while its agent isn't running, where native
// agents dial in (VisorServer+NativeDialIn): what the session knows of its
// conversation (its id, how to resume it in a terminal), its settings, and
// a fork or branch asked for, with no CLI of the server's own behind it.
// Its agent starts under agent-wrapper (startsNativeAgent puts a driven
// process in its place); nothing is ever started through it. In place of
// the server's own Claude and Codex adapters (the old host path), which
// makeProcess makes only where native agents can't dial in, until that
// path is removed.

import Foundation
import VisorAgent
import VisorProtocol

@MainActor
final class IdleProcess: AgentProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions: Bool
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    /// The agent's own id for the conversation; nil before it has begun.
    let resumeID: String?
    /// The folder and the command line a terminal resumes it with.
    let cwd: String
    let tool: String
    var processID: Int32? { nil }

    init(agent: AgentKind, cwd: String, skipPermissions: Bool, resume: String?) {
        self.cwd = cwd
        self.skipPermissions = skipPermissions
        resumeID = resume
        tool = agent == .codex ? "codex" : "claude"
        (events, _) = AsyncStream.makeStream()
    }

    var resumeCommand: String? {
        guard let id = resumeID else { return nil }
        let folder = cwd.contains(" ") ? "'\(cwd)'" : cwd
        return "cd \(folder) && " + (tool == "codex" ? "codex resume \(id)" : "claude --resume \(id)")
    }

    func send(_ text: String) throws { throw NotRunning() }

    func start() throws { throw NotRunning() }

    func interrupt() {}

    func stop() {}

    func end(within deadline: Duration) async {}

    /// A fork or branch: its wrapper makes the copy (agent-wrapper's
    /// fork_session), from a conversation that has begun.
    func fork(at message: String?) -> Bool { resumeID != nil }

    /// Why nothing was sent or started through it.
    struct NotRunning: LocalizedError {
        var errorDescription: String? {
            "This session's agent starts under agent-wrapper, which isn't available on this computer now (no driver, or no agent-wrapper)."
        }
    }
}

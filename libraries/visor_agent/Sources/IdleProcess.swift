// A native session's process while its agent isn't running, where native
// agents dial in (VisorServer+NativeDialIn): what the session knows of its
// conversation (its id, how to resume it in a terminal), its settings, and
// a fork or branch asked for, with no CLI of the server's own behind it.
// Its agent starts under agent-wrapper (startsNativeAgent puts a driven
// process in its place); nothing is ever started through it.

import Foundation
import VisorProtocol

@MainActor
public final class IdleProcess: AgentProcess {
    public let events: AsyncStream<AgentEvent>
    public var skipPermissions: Bool
    public var model: String?
    public var effort: String?
    /// The agent's own id for the conversation; nil before it has begun.
    public let resumeID: String?
    /// The folder and the command line a terminal resumes it with.
    public let cwd: String
    public let tool: String

    public init(agent: AgentKind, cwd: String, skipPermissions: Bool, resume: String?) {
        self.cwd = cwd
        self.skipPermissions = skipPermissions
        resumeID = resume
        tool = agent.tool
        (events, _) = AsyncStream.makeStream()
    }

    public var resumeCommand: String? {
        guard let id = resumeID else { return nil }
        let folder = cwd.contains(" ") ? "'\(cwd)'" : cwd
        return switch tool {
        case "codex": "cd \(folder) && codex resume \(id)"
        case "claude": "cd \(folder) && claude --resume \(id)"
        default: nil
        }
    }

    public func send(_ text: String) throws { throw NotRunning() }

    public func start() throws { throw NotRunning() }

    public func interrupt() {}

    public func stop() {}

    public func end(within deadline: Duration) async {}

    /// A fork or branch: its wrapper makes the copy (agent-wrapper's
    /// fork_session), from a conversation that has begun.
    public func fork(at message: String?) -> Bool { resumeID != nil }

    /// Why nothing was sent or started through it.
    public struct NotRunning: LocalizedError {
        public var errorDescription: String? {
            "This session's agent starts under agent-wrapper, which isn't available on this computer now (no driver, or no agent-wrapper)."
        }
    }
}

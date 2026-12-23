// One session given another working directory on this computer, the rest
// left where they are: what a session's inspector changes (Working
// Directory…; the server ends its agent, moves it, keeps its record and
// resumes it there). Its own conversation goes with it, by id; what the
// old folder has besides is copied to the new folder, never taken from it
// (another session, or Claude Code run there outside Visor, still uses it):
//
// - Claude Code (FolderMove+Claude): the transcript (`<id>.jsonl`) and its
//   folder (`<id>/`: subagents, tool results) move from the project they're
//   in to the one Claude Code keeps for the new folder. The old project's
//   memory and the `.claude.json` entry for the old folder are copied, and
//   merged. The prompt history is left as it is: it's history, not state.
// - Codex (FolderMove+Codex): the thread's rollout, its session meta given
//   the new folder (Codex resumes by thread id; the folder there is a
//   record).
// - Visor's record: its folder and resume command (`moved(_:to:)`, the
//   plan's `session`), for the server to keep.
//
// A plan changes nothing. Applying it moves the transcript first, by a
// rename within Claude's projects, after every name it moves to is seen to
// be free: a failure until then stops the move with nothing changed. Once
// the transcript has moved, the move is made (the session is in the new
// folder, whose project has its conversation), and what goes wrong after
// it (copying the memory or the `.claude.json` entry) is a warning in the
// outcome, never a failure that would leave the session in a folder its
// conversation has left.

import ClaudeTranscript
import Foundation
import VisorAgent
import VisorProtocol
import VisorSystem

/// One session's move to another working directory, planned and then
/// applied to its agent's files.
public struct FolderMove: Sendable {
    /// The new working directory, as asked for.
    public var target: String
    /// Claude Code's folder (~/.claude, or $CLAUDE_CONFIG_DIR): `projects`.
    public var claude: URL
    /// Claude Code's `.claude.json`, with its entries by folder.
    public var claudeConfig: URL
    /// Codex's folder (~/.codex, or $CODEX_HOME): `sessions`.
    public var codex: URL

    public init(target: String, claude: URL, claudeConfig: URL, codex: URL) {
        self.target = target
        self.claude = claude
        self.claudeConfig = claudeConfig
        self.codex = codex
    }

    /// The agents' files under `home` as they are kept when nothing moves
    /// them: ~/.claude, ~/.claude.json, ~/.codex.
    public init(target: String, home: URL) {
        self.init(target: target, claude: home.appendingPathComponent(".claude", isDirectory: true),
                  claudeConfig: home.appendingPathComponent(".claude.json", isDirectory: false),
                  codex: home.appendingPathComponent(".codex", isDirectory: true))
    }

    /// Where this computer's agents keep their files, as the agents the
    /// server starts find them: Claude's folder ($CLAUDE_CONFIG_DIR, whose
    /// `.claude.json` is inside it, or ~/.claude and ~/.claude.json) and
    /// Codex's ($CODEX_HOME, or ~/.codex).
    package static func onThisComputer(target: String,
                                       environment: [String: String] = ProcessInfo.processInfo.environment) -> FolderMove {
        let home = SessionCatalog.home
        let claude = ClaudeSessionFiles.configDirectory(home: home, environment: environment)
        let configSet = !(environment["CLAUDE_CONFIG_DIR"] ?? "").isEmpty
        return FolderMove(target: target, claude: claude,
                          claudeConfig: (configSet ? claude : home).appendingPathComponent(".claude.json", isDirectory: false),
                          codex: SessionCatalog.codexRoot(environment: environment))
    }

    /// What moving the session would change.
    public struct Plan: Sendable, Equatable {
        /// Visor's session as it will be: its new folder and resume command.
        public var session: SessionInfo
        /// The folder it leaves.
        public var from: String
        /// Its agent's own id for the conversation: Claude Code's session,
        /// Codex's thread; nil before it has one.
        public var resumeID: String?
        /// Claude Code's project the conversation is in, and the one for the
        /// new folder, by name; nil for another agent's session. The same
        /// name twice where the new folder is the old one under another name
        /// as Claude Code sees it: nothing of Claude's moves.
        public var claudeFrom: String?
        public var claudeTo: String?
        /// What moves from the one project to the other: `<id>.jsonl`, and
        /// `<id>` where it has a folder.
        public var claudeFiles: [String] = []
        /// The memory files brought to the new project (MEMORY.md aside),
        /// and those of them whose names are taken there, each with its new
        /// name (by `<project>/memory/<name>`).
        public var memoryFiles: [String] = []
        public var memoryRenames: [String: String] = [:]
        /// `.claude.json` has an entry for the old folder.
        public var claudeConfigEntry = false
        /// The Codex thread's rollout, given the new folder.
        public var codexRollout: String?
    }

    /// What applying a plan did, a line each, and what it couldn't do once
    /// the move was made (the session is in the new folder all the same).
    public struct Outcome: Sendable, Equatable {
        public var done: [String] = []
        public var warnings: [String] = []
    }

    /// The folder a session can be given, as it's kept (absolute, without
    /// a trailing slash): one that exists, is a folder and can be read,
    /// other than `current`. The same folder by another name is allowed (a
    /// link to it, or the name it has now that the old one is a link to
    /// it): Claude Code keeps its project by the name, so that's a move.
    public static func checkFolder(_ folder: String, from current: String) throws -> String {
        let resolved = normalized(HostFolders.resolve(folder.trimmingCharacters(in: .whitespacesAndNewlines)))
        guard resolved.hasPrefix("/") else { throw FolderMoveError.notAbsolute(folder) }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isFolder) else { throw FolderMoveError.missing(resolved) }
        guard isFolder.boolValue else { throw FolderMoveError.notAFolder(resolved) }
        guard FileManager.default.isReadableFile(atPath: resolved) else { throw FolderMoveError.unreadable(resolved) }
        guard resolved != normalized(HostFolders.resolve(current)) else { throw FolderMoveError.sameFolder(resolved) }
        return resolved
    }

    /// The session as it is in `folder`: its folder, and its resume
    /// command's (`cd <folder> && …`); the rest as it was.
    public static func moved(_ info: SessionInfo, to folder: String) -> SessionInfo {
        var moved = info
        moved.cwd = folder
        if let command = info.resumeCommand {
            // As the agents' processes write it: quoted where it has a space.
            for old in [quoted(info.cwd), info.cwd] where command.hasPrefix("cd \(old) && ") {
                moved.resumeCommand = "cd \(quoted(folder)) && " + command.dropFirst("cd \(old) && ".count)
                break
            }
        }
        return moved
    }

    /// The plan for `session`, given `target`: `resumeID` its agent's id
    /// for the conversation. Changes nothing.
    public func plan(_ session: SessionInfo, resumeID: String?) throws -> Plan {
        let folder = try Self.checkFolder(target, from: session.cwd)
        let resumeID = resumeID.flatMap { $0.isEmpty ? nil : $0 }
        var plan = Plan(session: Self.moved(session, to: folder), from: Self.normalized(HostFolders.resolve(session.cwd)), resumeID: resumeID)
        switch session.agent {
        case .claude: planClaude(&plan)
        case .codex:
            plan.codexRollout = resumeID.flatMap { codexRollout(for: $0) }.flatMap { file in
                Self.metaFolder(Self.firstLine(file)) == folder ? nil : file.path
            }
        // pi's conversation is found by id under its project's folder alone
        // (SessionCatalog+Pi), and moving that file is not planned here yet.
        case .pi: break
        // An agent Visor no longer offers keeps no files of its here.
        case .unavailable: break
        }
        return plan
    }

    /// Carries a plan out on the agent's files (Visor's record is the
    /// server's to keep). Throws, with nothing changed, until the move is
    /// made; after that, what couldn't be done is in the outcome's warnings.
    @discardableResult
    public func apply(_ plan: Plan) throws -> Outcome {
        var outcome = Outcome()
        try applyClaude(plan, into: &outcome)
        // Codex's one file: rewritten whole (atomically), or not at all.
        if let path = plan.codexRollout {
            try rewriteRollout(URL(fileURLWithPath: path), folder: plan.session.cwd)
            outcome.done.append("Codex: the rollout given \(plan.session.cwd)")
        }
        return outcome
    }

    /// A plan as lines for a person (the server's log).
    public static func describe(_ plan: Plan) -> [String] {
        let session = plan.session
        var lines = ["\(session.id) \(session.agent.rawValue) \"\(session.title)\" from \(plan.from) to \(session.cwd):"]
        if let from = plan.claudeFrom, let to = plan.claudeTo {
            if from == to {
                lines.append("  Claude project \(to): the new folder's already; nothing in it moves")
            } else {
                let files = plan.claudeFiles.isEmpty ? "no conversation found" : plan.claudeFiles.joined(separator: ", ") + " moved"
                lines.append("  Claude project \(from) → \(to): \(files)")
                lines.append("  memory: \(plan.memoryFiles.count) files copied (the old project keeps its own)")
                for (old, new) in plan.memoryRenames.sorted(by: { $0.key < $1.key }) { lines.append("    \(old) → \(new) (its name is taken)") }
                if plan.claudeConfigEntry { lines.append("  .claude.json: \(plan.from)'s entry copied") }
            }
        }
        if let path = plan.codexRollout { lines.append("  Codex rollout \(path) given the folder") }
        lines.append("  Visor's record: " + (session.resumeCommand ?? session.cwd))
        return lines
    }

    /// Without a trailing slash ("/" itself kept).
    static func normalized(_ folder: String) -> String {
        var folder = folder
        while folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
        return folder
    }

    static func quoted(_ path: String) -> String { path.contains(" ") ? "'\(path)'" : path }

    /// A line of JSON as an object, or nil.
    static func object(_ line: Substring) -> [String: Any]? {
        guard !line.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }
}

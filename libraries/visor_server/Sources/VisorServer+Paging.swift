// Where a driven session's conversation file is, so that its turns from
// before its wrapper's rows can be paged back to (SessionRecord
// .indexForPaging): the Sessions container's sessions write under its
// Claude folder on the Sessions volume (CLAUDE_CONFIG_DIR, the same path
// here), not this computer's own; a native session that dials in writes
// where a native agent always has. A runner's session is on another
// computer, and has none here.

import ClaudeTranscript
import Foundation
import VisorAgent

extension VisorServer {
    func pagingLog(of record: SessionRecord) -> (url: URL, format: AgentLog.Format)? {
        guard record.driven, let move = record.move else { return nil }
        let conversation = move.resumeOnRunner
        guard !conversation.isEmpty else { return nil }
        let cwd = move.workingDirectory.isEmpty ? record.info.cwd : move.workingDirectory
        if isInContainer(record) {
            guard record.info.agent == .claude, let sessions = sessionsContainer?.sharedFolders.first else { return nil }
            let projects = URL(fileURLWithPath: Self.containerClaudeFolder(sessions: sessions), isDirectory: true)
                .appendingPathComponent("projects", isDirectory: true)
            return ClaudeSessionFiles.locate(sessionID: conversation, cwd: cwd, projects: projects).map { ($0, .claude) }
        }
        if isDialIn(record) { return AgentLog.locate(agent: record.info.agent, id: conversation, cwd: cwd) }
        return nil
    }
}

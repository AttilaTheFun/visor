// A session's subagents (docs/sub-sessions.md): what its agent sent off
// with its Agent tool, read from the agent's own files (ClaudeSubagent), a
// row and a capsule each until the person closes it, its conversation on a
// page of its own; the person's words for one passed on by the session's
// agent while it runs, and once it has finished, its conversation gone on
// with as a session of its own.

import Foundation
import VisorAgent
import VisorProtocol

extension VisorServer {
    /// Reads the session's subagents again when the agent did something
    /// that may have changed them: sent one off, heard back from one, or
    /// changed what runs in the background; at most every two seconds
    /// while they work, and once more at the end of each turn.
    func noteSubagents(after event: AgentEvent, of record: SessionRecord) {
        switch event {
        case .toolStarted(let call, let name, _, _) where TurnStatus.kind(of: name) == .subagent:
            record.subagentCalls.insert(call)
            // Its files are written a moment after the call.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                refreshSubagents(of: record)
            }
        case .subagents:
            if let read = record.subagentsRead, ContinuousClock.now - read < .seconds(2) { return }
            refreshSubagents(of: record)
        case .background, .toolFinished:
            guard !record.watchedSubagents.isEmpty || record.info.background.contains(where: { $0.kind == .subagent }) else { return }
            refreshSubagents(of: record)
        case .busy(false):
            // Also when the agent has gone, which ends its turn.
            guard !record.watchedSubagents.isEmpty else { return }
            refreshSubagents(of: record)
        default:
            return
        }
    }

    /// The session's conversation on this computer, as its files keep it
    /// (its subagents, a fork's or a branch's source): its agent's own, or a
    /// native session's under agent-wrapper (a dial-in's), the one its
    /// wrapper said, kept here as the host's agent keeps it. Nil for a
    /// session in the Sessions container or on a runner, whose files are
    /// that place's. Nil too before the first turn: what a move, a backup,
    /// an export or a super-compaction checks before reading its files.
    func localConversation(of record: SessionRecord) -> String? {
        if let id = record.process.resumeID, !id.isEmpty { return id }
        guard isDialIn(record) else { return nil }
        let id = nativeConversation(of: record)
        return id.isEmpty ? nil : id
    }

    /// A Claude session's conversation in the Sessions container: its file
    /// there (the container's Claude folder, as paging reads it), beside
    /// which its subagents are kept. Nil for any other session.
    func containerConversationFile(of record: SessionRecord) -> URL? {
        guard isInContainer(record), record.info.agent == .claude else { return nil }
        return pagingLog(of: record)?.url
    }

    /// The session's subagents as its agent's files have them: each one
    /// running, and each seen running here, until the person closes it.
    func refreshSubagents(of record: SessionRecord) {
        record.subagentsRead = .now
        guard record.pendingFork == nil, let harness = harnesses.harness(for: record.info.agent) else { return }
        var all: [SubagentInfo]
        if let file = containerConversationFile(of: record) {
            all = ClaudeHarness.subagents(of: file)
        } else {
            guard let id = localConversation(of: record) else { return }
            all = harness.subagents(id: id, cwd: record.info.cwd)
        }
        if harness.listsSubagentsInBackground { all = all.map { Self.asItsAgentHasIt($0, in: record) } }
        for agent in all where agent.running || agent.call.map(record.subagentCalls.contains) == true {
            record.watchedSubagents.insert(agent.id)
        }
        let shown = all.filter { !record.closedSubagents.contains($0.id) && record.watchedSubagents.contains($0.id) }
        guard shown != record.info.subagents else { return }
        record.info.subagents = shown
        saveArchive()
        broadcastSessions()
    }

    /// A subagent its agent's files leave unfinished, as the agent itself
    /// has it: running only while its agent is, and only while it is on
    /// the agent's background list or its call is still going (one sent off
    /// in the foreground). Off both, it ended without its files saying so:
    /// killed, or gone with an agent that has since been started again. A
    /// list missed while no server listened says nothing either way.
    static func asItsAgentHasIt(_ subagent: SubagentInfo, in record: SessionRecord) -> SubagentInfo {
        guard subagent.running else { return subagent }
        var subagent = subagent
        if record.info.agentState == .stopped {
            subagent.running = false
        } else if record.backgroundKnown {
            let listed = record.info.background.contains { $0.id == subagent.id }
            let calling = subagent.call.map { call in record.turnStatus.contains { $0.id == call && $0.running } } ?? false
            subagent.running = listed || calling
        }
        return subagent
    }

    /// Subagents a launch found listed as running, read again once it knows
    /// whether their agent still runs.
    func recheckSubagents(of record: SessionRecord) {
        guard record.info.subagents.contains(where: \.running) else { return }
        refreshSubagents(of: record)
    }

    /// `GET /sessions/{id}/subagents/{agent}`: a subagent's conversation.
    func subagentTranscript(of record: SessionRecord, agent: String) -> [TranscriptEntry] {
        if let file = containerConversationFile(of: record) { return ClaudeHarness.subagentTranscript(of: file, subagent: agent) }
        guard let id = localConversation(of: record), let harness = harnesses.harness(for: record.info.agent) else { return [] }
        return harness.subagentTranscript(id: id, cwd: record.info.cwd, subagent: agent)
    }

    /// `toSubagent`: the person's words for a subagent, handed to the
    /// session's agent to pass on with its SendMessage, as it alone reaches
    /// a subagent that is running.
    func performToSubagent(_ envelope: Envelope, from client: ClientConnection?) {
        guard let record = session(envelope.session), let agent = envelope.id,
              let subagent = record.info.subagents.first(where: { $0.id == agent }) else { return }
        let words = (envelope.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        guard subagent.running else {
            client?.send(.error("\(subagent.description.isEmpty ? "That subagent" : subagent.description) has finished."))
            return
        }
        guard let harness = harnesses.harness(for: record.info.agent) else { return }
        deliver(harness.wordsForSubagent(words, to: subagent), to: record)
    }

    /// `fork` with the `subagent` origin: a finished subagent's
    /// conversation gone on with as a session of its own, under the
    /// session that sent it off and in place of the subagent's row; with
    /// `text`, said to it at once.
    func continueSubagent(_ envelope: Envelope, of parent: SessionRecord, from client: ClientConnection?) {
        // Its copy would be the container's, and a session of its own there
        // is not made yet.
        guard containerConversationFile(of: parent) == nil else {
            client?.send(.error("A subagent of a session in the Sessions container can't be gone on with as a session of its own yet."))
            return
        }
        guard let from = localConversation(of: parent), let agent = envelope.subagent,
              let harness = harnesses.harness(for: parent.info.agent),
              let subagent = harness.subagents(id: from, cwd: parent.info.cwd).first(where: { $0.id == agent }) else {
            client?.send(.error("There is no such subagent to go on with."))
            return
        }
        let name = subagent.description.isEmpty ? "That subagent" : subagent.description
        guard !subagent.running else {
            client?.send(.error("\(name) is still working: message it through \(parent.info.agent.title)."))
            return
        }
        guard let resume = harness.continueSubagent(id: from, cwd: parent.info.cwd, subagent: agent) else {
            client?.send(.error("\(parent.info.agent.title) can't go on with \(name) as a session of its own."))
            return
        }
        let id = envelope.id ?? UUID().uuidString
        let given = (envelope.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = given.isEmpty ? subagent.description : given
        var info = SessionInfo(id: id, agent: parent.info.agent, cwd: parent.info.cwd,
                               title: title.isEmpty ? Self.subSessionTitle(.subagent, of: parent.displayName) : String(title.prefix(60)),
                               skipPermissions: parent.info.skipPermissions, model: parent.info.model, effort: parent.info.effort,
                               created: Date().timeIntervalSince1970)
        info.route = parent.info.route
        info.parent = parent.info.id
        info.origin = .subagent
        let past = harness.subagentTranscript(id: from, cwd: parent.info.cwd, subagent: agent)
        let record = SessionRecord(info: info, process: makeProcess(info, resume: resume), entries: past)
        record.refreshResume()
        sessions.append(record)
        if let client { record.subscribers.insert(ObjectIdentifier(client)) }
        // The session's row stands for it from now on.
        parent.closedSubagents.insert(agent)
        parent.info.subagents.removeAll { $0.id == agent }
        Self.log("session from a subagent: \(info.title) of \(parent.displayName)")
        saveArchiveNow()
        broadcastSessions()
        let words = (envelope.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { deliver(words, to: record) }
    }

    /// `closeSubagent`: the person is done with a subagent's row.
    func performCloseSubagent(_ envelope: Envelope) {
        guard let record = session(envelope.session), let agent = envelope.id else { return }
        record.closedSubagents.insert(agent)
        record.info.subagents.removeAll { $0.id == agent }
        saveArchive()
        broadcastSessions()
    }
}

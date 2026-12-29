// The agent's own log as the transcript of record: found, read into the
// cache, followed as it grows, and reconciled with what the user sent.

import ClaudeTranscript
import Foundation
import MessageCache
import VisorAgent
import VisorProtocol

extension SessionRecord {
    /// Waits until the file has been read in once more than `count`.
    func waitForFile(past count: Int, timeout: TimeInterval = 5) async {
        let limit = Date().addingTimeInterval(timeout)
        while fileLoads <= count, Date() < limit { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// Told to the user when the chat leaves a branch behind.
    static func forkNotice(lost: Int) -> String {
        let gone = lost == 1 ? "One message shown here" : "\(lost) messages shown here"
        return "Another Claude Code resumed this session and sent a newer message on a different branch: the session was forked. The chat now follows that newer branch. \(gone) before this was on the branch left behind and is no longer part of the conversation."
    }

    /// Reads the session's file into the transcript and follows it from
    /// there. Rows the server made itself for what the user said stay
    /// where they are; the file's copy of the same words is not a second
    /// row. Called once the agent has a session id, and again after a
    /// restart (the file is found and read again).
    func followFile() {
        // A fork not yet made resumes its parent's id: that file is the
        // parent's, and this session's is the copy's, once it says its id.
        guard let id = process.resumeID, pendingFork == nil else { return }
        stopFollowing()
        followed = id
        let agent = info.agent, cwd = info.cwd, session = info.id
        following = Task { [weak self] in
            // Not written yet (the agent announces its id before its first
            // record): looked for again shortly, for as long as a first
            // turn could take.
            var log = AgentLog.locate(agent: agent, id: id, cwd: cwd)
            var looks = 0
            while log == nil, looks < 240 {
                looks += 1
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                log = AgentLog.locate(agent: agent, id: id, cwd: cwd)
            }
            guard let log, !Task.isCancelled else { return }
            // The cache catches up with the file off the main actor and
            // hands over the window to show; then each line as the agent
            // writes it.
            let indexer = SessionIndexer(store: ServerCache.shared, sessionID: session, url: log.url, window: Self.servedRows, format: log.format,
                                         head: self?.head)
            self?.indexer = indexer
            for await event in indexer.events() {
                guard let self else { return }
                switch event {
                case .loaded(let loaded): self.apply(loaded: loaded)
                case .lines(let lines): self.apply(lines: lines)
                case .elsewhere(let elsewhere): self.wentOn(elsewhere: elsewhere)
                }
            }
        }
    }

    /// The file is no longer read: the session has ended, or is about to
    /// be read again.
    func stopFollowing() {
        following?.cancel()
        following = nil
        indexer = nil
        followed = nil
        pagedFile = nil
    }

    /// A driven session's file indexed for paging back (`earlier`), and
    /// followed so its index keeps up, its lines never taken as rows: the
    /// rows come from the wrapper (DrivenProcess), and the file's own would
    /// be them again. Its wrapper's rows are those since it started (and a
    /// restarted server holds only its last ones), so the turns before are
    /// the file's to page back to: once it has rows, the client is told
    /// there are more. The session's indexer, as it is now: a session
    /// that isn't driven keeps its own, and one whose file isn't found
    /// (yet) has none.
    @discardableResult
    func indexForPaging() async -> SessionIndexer? {
        guard driven else { return indexer }
        guard let log = pagingLog?() else { return pagedFile == nil ? nil : indexer }
        if let indexer, pagedFile == log.url { return indexer }
        stopFollowing()
        pagedFile = log.url
        let indexer = SessionIndexer(store: ServerCache.shared, sessionID: info.id, url: log.url, window: Self.servedRows, format: log.format)
        self.indexer = indexer
        let (ready, loaded) = AsyncStream<Bool>.makeStream()
        following = Task {
            for await event in indexer.events() {
                guard case .loaded(let page) = event else { continue }
                loaded.yield(!page.rows.isEmpty)
                loaded.finish()
            }
            loaded.finish()
        }
        var hasRows = false
        for await rows in ready {
            hasRows = rows
            break
        }
        guard self.indexer === indexer else { return self.indexer }
        if hasRows, !moreBefore {
            moreBefore = true
            onFileReplaced?()
        }
        return indexer
    }

    /// The file as read: the conversation is the branch that holds its
    /// last line — what an agent resuming now would continue. If the last
    /// prompt this chat showed is on a branch beside it, the session was
    /// forked elsewhere and moved on; the chat follows, and says so.
    func apply(loaded: SessionIndexer.Loaded) {
        var forked = false
        if !switchingBranch, let last = shownPrompts.last, loaded.abandoned.contains(last) {
            notice = Self.forkNotice(lost: shownPrompts.filter { loaded.abandoned.contains($0) }.count)
            forked = true
        }
        if switchingBranch {
            // Moved to the newest branch at the user's word: what this chat
            // showed is behind it, which is no fork to tell of.
            switchingBranch = false
            forked = true
        }
        let told = notice != nil
        head = loaded.head ?? head
        leaf = loaded.leaf ?? leaf
        wentOn(elsewhere: loaded.elsewhere)
        shownPrompts = Array(loaded.prompts.suffix(Self.rememberedPrompts))
        moreBefore = loaded.more
        let before = entries.map(\.id)
        if !loaded.rows.isEmpty {
            firstFollows = loaded.follows
            // Fewer rows may be held now than when words were sent.
            let held = Set(loaded.rows.map(\.id))
            if entries.contains(where: { held.contains($0.id) }) { noLongerCounts(entries.filter { !held.contains($0.id) }) }
            entries = loaded.rows
            settle(in: entries)
        }
        // A goal or loop set before the rows shown: the cache has it.
        noteMarks(lookingBack: true)
        // Forked elsewhere: the thread is another branch. Clients start
        // again from it (a new generation, answered whole, with `reset`)
        // and are told why (the notice).
        if forked { startNewGeneration() }
        if told || entries.map(\.id) != before { onFileReplaced?() }
        // A session read from its file for the first time has no summary yet.
        if info.preview == nil { noteLatest(at: info.created) }
        fileLoads += 1
    }

    /// Lines of the conversation as the agent writes them.
    func apply(lines: [SessionIndexer.Line]) {
        var changed: [TranscriptEntry] = []
        for line in lines {
            if line.isPrompt, !isOurs(prompt: line.record) {
                // A prompt this server did not send: another agent is on
                // the session. The file followed is an idle session's (a
                // running agent's rows come from its wrapper), so as it
                // stands now it is what the next agent resumes — read it
                // again, which tells the user if that means a fork.
                followFile()
                return
            }
            if line.isMessage, let uuid = line.uuid { leaf = uuid }
            if line.isPrompt, let uuid = line.uuid {
                head = uuid
                shownPrompts.append(uuid)
                if shownPrompts.count > Self.rememberedPrompts * 2 { shownPrompts.removeFirst(Self.rememberedPrompts) }
            }
            for row in line.rows where take(fileRow: row) { changed.append(row) }
        }
        if !changed.isEmpty { onFileRows?(changed) }
        // A long session holds only its end here; the store, all of it.
        letGoOfOldRows()
    }

    /// The file's newest message is on another branch (its latest prompt),
    /// or back on this one (nil): offered to the user to choose between
    /// (`info.otherBranch`) unless they kept this branch already over the
    /// same one; meanwhile the agent resumes on this branch.
    func wentOn(elsewhere: String?) {
        guard elsewhere != otherBranch else { return }
        // The other branch went on further: the choice is offered again.
        if elsewhere != nil { branchKept = false }
        otherBranch = elsewhere
        info.otherBranch = branchKept ? nil : elsewhere
        onInfoChanged?()
    }

    /// The user keeps this branch: not offered again until the other goes
    /// on, and the agent carries this one on with the next message.
    func keepBranch() {
        branchKept = true
        info.otherBranch = nil
    }

    /// How many of these rows are the user's, in these words.
    func userRows(_ rows: [TranscriptEntry], saying text: String) -> Int {
        rows.filter { $0.role == .user && Self.sameWords($0.text, text) }.count
    }

    /// Drops the words sent that these rows now carry.
    func settle(in rows: [TranscriptEntry]) {
        unwritten.removeAll { userRows(rows, saying: $0.text) > $0.seen }
        noteDelivered()
    }

    /// Whether a prompt in the file is one this server sent — words it has
    /// sent and not yet seen written — or one the agent fed itself (a
    /// command's expansion, a reminder).
    func isOurs(prompt record: ClaudeRecord?) -> Bool {
        guard case .user(let text, _)? = record?.kind else { return true }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("<") { return true }
        return unwritten.contains { Self.sameWords(trimmed, $0.text) }
    }

    /// Follows the file the first time anyone looks at a resumed session.
    func followFileIfNeeded() {
        guard indexer == nil else { return }
        followFile()
    }

    /// Whether the file's copy of a user message is the server's: the
    /// same words, or the same words followed by the attached pictures'
    /// paths the server added for the agent.
    nonisolated static func sameWords(_ fileText: String, _ rowText: String) -> Bool {
        // Both trimmed: the file keeps the prompt without the whitespace
        // around it, and a message typed on a phone often ends in a space.
        let file = fileText.trimmingCharacters(in: .whitespacesAndNewlines)
        let row = rowText.trimmingCharacters(in: .whitespacesAndNewlines)
        return file == row || (!row.isEmpty && file.hasPrefix(row + "\n\nAttached "))
            || (row.isEmpty && file.hasPrefix("Attached ")) || CommandWords.same(file, row)
    }

    /// Puts one row from the file into the transcript: a new row goes on the
    /// end, a row it already has (a reply growing) changes in place.
    func take(fileRow row: TranscriptEntry) -> Bool {
        if let index = entries.firstIndex(where: { $0.id == row.id }) { entries[index] = row } else { entries.append(row) }
        if row.role == .user { settle(in: entries) }
        noteLatest()
        return true
    }
}

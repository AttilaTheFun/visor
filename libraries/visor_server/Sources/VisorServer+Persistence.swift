// The sessions written down and read back: the store (server.sqlite,
// SessionStore), what a launch carries on with, and the agents an earlier
// build left on the old host path (VisorServer+HostPathUpdate).

import ClaudeTranscript
import MessageCache
import Foundation
import VisorAgent
import VisorProtocol
import VisorSystem

extension VisorServer {
    /// Which sessions this launch carries on with. Whatever was running
    /// when the app went away comes back running — that is the default and
    /// needs no argument. The launch list only narrows it:
    ///     open -a "Visor Server" --args --resume-sessions <id>,<id>
    ///     VISOR_RESUME=none "…/Visor Server.app/Contents/MacOS/Visor Server"
    /// ("all" is the default; "none" brings everything back idle instead.)
    static func requestedResumes() -> Set<String> {
        var raw = ProcessInfo.processInfo.environment["VISOR_RESUME"] ?? ""
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--resume-sessions"), arguments.index(after: flag) < arguments.endIndex {
            raw += "," + arguments[arguments.index(after: flag)]
        }
        let asked = Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        return asked.isEmpty ? ["all"] : asked
    }

    func loadSessions() {
        guard let stored = readStore() else { return }
        let asked = Self.requestedResumes()
        var hostPath: [(record: SessionRecord, owed: Bool)] = []
        for item in stored {
            var info = item.info
            info.busy = false
            info.ended = false
            // A stopped agent stays stopped; one the app went away under
            // while it started or stopped is where it was going.
            switch info.agentState {
            case .stopped?, .stopping?: info.agentState = .stopped
            default: info.agentState = info.archived ? .stopped : .running
            }
            // What ran in the background ran in an agent that has gone
            // (an agent says its list when one changes, not when it
            // starts with none, so a kept list would stay up for good),
            // and so did its subagents.
            // Of that, what the session's agent waited on (not its task
            // list): it is told it stopped (SessionRecord.lostBackground).
            let lost = info.archived ? [] : SessionRecord.backgroundProcesses(info.background)
            info.background = []
            for index in info.subagents.indices { info.subagents[index].running = false }
            // An agent an earlier build ran on the old host path: it still
            // holds the session, so it goes (at its turn's end, if it was
            // in one) before the session's agent starts under agent-wrapper.
            let onHostPath = item.driven != true && (item.agentPID != nil || item.host != nil)
            // Running when we went away, so running again now. Not a
            // driven session's: its agent runs on its runner, and went on
            // working while this server was away.
            let carried = !asked.contains("none") && (asked.contains(info.id) || asked.contains("all"))
            let resumes = item.interrupted == true && carried
            if !onHostPath, item.driven != true, resumes || (carried && !lost.isEmpty) {
                pendingResumes.append(info.id)
            }
            var entries = item.entries
            if item.shape != StoredSession.currentShape, let resume = item.resumeID {
                let rebuilt = harnesses.harness(for: info.agent)?.transcript(id: resume, cwd: info.cwd, limit: SessionRecord.servedRows) ?? []
                if !rebuilt.isEmpty { entries = rebuilt }
            }
            // A session that ran in a container of its own (gone in 0.50):
            // its agent runs on this computer from now on.
            if let container = info.container {
                Self.log("session \(info.id) left its container \(container.id), which Visor no longer makes: its agent runs on this computer now")
                info.container = nil
            }
            // A contained session always auto-approves (VisorServer+Permissions).
            info = withPermissions(info)
            // A driven agent's process is its wrapper's stream, which comes
            // back when the wrapper dials again (VisorDriver). Until the
            // driver is there, one that starts nothing here: a driven
            // session never quietly becomes this computer's (visor#424).
            let driven = item.driven == true
            let process = driven ? (drivenProcess?(info) ?? AwaitingDriverProcess()) : makeProcess(info, resume: item.resumeID)
            let record = SessionRecord(info: info, process: process, entries: entries,
                                       shownPrompts: item.shownPrompts ?? [], notice: item.notice)
            record.driven = driven
            record.takeUp(moreBefore: item.moreBefore, follows: item.follows)
            record.move = driven ? item.move : nil
            record.refreshResume()
            record.interrupted = item.interrupted ?? false
            record.heldByContainer = item.heldByContainer ?? false
            record.toldOfDisk = item.toldOfDisk.flatMap(PlacedContainer.init(rawValue:))
            record.wakeUps = info.archived ? [] : item.wakeUps ?? []
            record.lostBackground = lost
            record.reportedUsage = item.reportedUsage
            record.head = item.head
            record.leaf = item.leaf
            record.otherBranch = item.otherBranch
            record.branchKept = item.branchKept ?? false
            if let fork = item.fork { _ = record.startFork(fork) }
            record.watchedSubagents = Set(item.watchedSubagents ?? [])
            record.closedSubagents = Set(item.closedSubagents ?? [])
            record.mcpSwitched = item.mcpSwitched ?? [:]
            record.mailbox = item.mailbox ?? Mailbox()
            // The outbox, lined up with its words (a file from before it was
            // kept has words and no files).
            let files = item.queuedImages ?? []
            record.queuedImages = info.queued.indices.map { $0 < files.count ? files[$0] : [] }
            // And where each came from; from before that was kept, told by
            // its words: mail by its form, the server's nudges by theirs.
            let origins = item.queuedOrigins ?? []
            record.queuedOrigins = info.queued.indices.map { $0 < origins.count ? origins[$0] : SessionRecord.origin(of: info.queued[$0]) }
            record.primePreview()
            if onHostPath {
                record.held = true
                record.hostPathAgent = (item.agentPID, item.host)
                hostPath.append((record, resumes))
            }
            sessions.append(record)
        }
        if !stored.isEmpty { saveArchiveNow() }
        // Until its old agent is gone, what is said to a session waits.
        for left in hostPath {
            Task { await moveOffHostPath(left.record, owed: left.owed) }
        }
    }

    /// The sessions as the store has them, pinned as their rows say
    /// (sessions.json's read into it first, the first time, and the pins
    /// messages.sqlite kept: VisorServer+SessionImport), and each one's row
    /// noted as written. Nil when there's no store to read: it couldn't be
    /// opened, or read, and nothing is written this launch (lastError says
    /// why).
    func readStore() -> [StoredSession]? {
        let name = Self.storeURL.lastPathComponent
        let store: SessionStore
        let rows: [SessionStore.Row]
        do {
            store = try SessionStore(path: Self.storeURL.path)
        } catch {
            refuseStore("Could not open \(name): \(error). Sessions are not being saved.")
            return nil
        }
        sessionStore = store
        guard importLegacyStore(into: store) else { return nil }
        movePinsFromCache(into: store)
        do {
            rows = try store.rows()
        } catch {
            refuseStore("Could not read \(name): \(error). Sessions are not being saved.")
            return nil
        }
        var stored: [StoredSession] = []
        var read: [String: SessionStore.Row] = [:]
        for row in rows where read[row.id] == nil {
            // A row we cannot read is kept, and so is every other: nothing
            // is written until a build that reads them all.
            guard var session = try? JSONDecoder().decode(StoredSession.self, from: Data(row.stored.utf8)) else {
                refuseStore("Could not read the session \(row.title) (\(row.id)) in \(name). Sessions are not being saved.")
                return nil
            }
            // Its pin is the row's (an archived session isn't pinned).
            session.info.pinned = row.pinned && !session.info.archived
            read[row.id] = row
            stored.append(session)
        }
        writtenRows = read
        // Rows written before sizes were kept: read the sizes once now, so
        // an old thread lays out as steadily as a new one.
        for i in stored.indices {
            for j in stored[i].entries.indices where stored[i].entries[j].images.count > stored[i].entries[j].imageSizes.count {
                stored[i].entries[j].imageSizes = AgentImages.pixelSizes(paths: stored[i].entries[j].images)
            }
        }
        return stored
    }

    /// What a pid an earlier build wrote down is now.
    enum OldAgentCheck: Equatable, Sendable {
        /// Still the session's agent.
        case agent
        /// No process has it now.
        case gone
        /// Another process's (the pid reused), or an agent of another
        /// conversation or folder.
        case notAgent
        /// Running, but what it is couldn't be read: why.
        case unknown(String)
    }

    /// What became of an agent an earlier build left running.
    enum OrphanEnd: Equatable, Sendable {
        case ended
        case alreadyGone
        case notThatAgent
        case unchecked(String)

        /// As the update's log says it, after "(pid N) ".
        var said: String {
            switch self {
            case .ended: "ended"
            case .alreadyGone: "was already gone"
            case .notThatAgent: "isn't that agent any more (pid reused), left alone"
            case .unchecked(let why): "couldn't be checked: \(why), left alone"
            }
        }
    }

    /// Ends an agent an earlier build left running, when `pid` is still
    /// that agent (oldAgent): the pid alone is not trusted, since pids are
    /// reused. Says what it did.
    @concurrent
    static func endOrphan(pid: Int32, resume: String?, cwd: String) async -> OrphanEnd {
        let processes = ServerPlatform.current.processes
        switch await oldAgent(pid: pid, resume: resume, cwd: cwd) {
        case .gone: return .alreadyGone
        case .notAgent: return .notThatAgent
        case .unknown(let why): return .unchecked(why)
        case .agent: break
        }
        processes.terminate(pid)
        if await !Command.exited(pid, within: .seconds(2)) {
            processes.kill(pid)
            if await !Command.exited(pid, within: .seconds(2)) { return .unchecked("it was still running after SIGKILL") }
        }
        return .ended
    }

    /// Whether `pid` is still the session's agent: running, its command
    /// line Claude's or Codex's, and then either naming the session's
    /// conversation (`resume`), or, where it names no conversation at all
    /// (an agent started fresh; Codex's `codex app-server`), working in
    /// the session's folder (`cwd`). The folder only confirms this pid:
    /// it never finds another process.
    static func oldAgent(pid: Int32, resume: String?, cwd: String) async -> OldAgentCheck {
        let processes = ServerPlatform.current.processes
        guard pid > 1 else { return .notAgent }
        guard processes.isRunning(pid) else { return .gone }
        guard let command = await processes.commandLine(of: pid) else {
            return processes.isRunning(pid) ? .unknown("its command line can't be read") : .gone
        }
        guard command.contains("claude") || command.contains("codex") else { return .notAgent }
        if let resume, !resume.isEmpty, command.contains(resume) { return .agent }
        // On another conversation than the session's.
        if namesConversation(command) { return .notAgent }
        guard let folder = processes.workingDirectory(of: pid) else {
            return processes.isRunning(pid) ? .unknown("its working folder can't be read") : .gone
        }
        return samePath(folder, cwd) ? .agent : .notAgent
    }

    /// Whether an agent's command line names a conversation: Claude's
    /// `--resume`/`-r`/`--session-id`, Codex's `resume` subcommand (right
    /// after `codex` or `exec`).
    nonisolated static func namesConversation(_ command: String) -> Bool {
        let words = command.split(whereSeparator: \.isWhitespace)
        for (index, word) in words.enumerated() {
            if word == "--resume" || word == "-r" || word == "--session-id" || word.hasPrefix("--resume=") || word.hasPrefix("--session-id=") {
                return true
            }
            if word == "resume", index > 0, words[index - 1].hasSuffix("codex") || words[index - 1] == "exec" { return true }
        }
        return false
    }

    /// Whether two paths are the same folder: each with its links
    /// followed and made standard (a Mac's /var is /private/var).
    nonisolated static func samePath(_ one: String, _ other: String) -> Bool {
        func normal(_ path: String) -> String {
            URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
        }
        return one == other || normal(one) == normal(other)
    }

    /// Writes the sessions down soon: once, `archiveSaveDelay` after the
    /// first change, with every change made by then. Most changes are of a
    /// turn (its state, its queue, mail read and sent), and a turn makes
    /// many; written on each, the store (megabytes, with the sessions'
    /// mailboxes) cost the Mac about a gigabyte an hour when it was
    /// sessions.json, written whole. What must survive a crash (a session
    /// made or ended, an agent's pid, archiving) is written at once with
    /// saveArchiveNow, as is everything before a quit or a relaunch.
    func saveArchive() {
        guard !archiveSavePending else { return }
        archiveSavePending = true
        let delay = archiveSaveDelay
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, self.archiveSavePending else { return }
            self.saveArchiveNow()
        }
    }

    /// Writes the sessions down now (the name is historical: it began as
    /// the archive), and with them any change waiting to be: in one
    /// transaction, the rows of the sessions that changed since they were
    /// last written, the places and pins of those that moved in the list or
    /// were pinned or unpinned, and the rows of those gone. A session as it
    /// was is not written again.
    func saveArchiveNow() {
        archiveSavePending = false
        guard storeIsReadable, let store = sessionStore else { return }
        var put: [SessionStore.Row] = []
        var placed: [(id: String, position: Int, pinned: Bool)] = []
        var present: Set<String> = []
        do {
            for (position, record) in sessions.enumerated() {
                let session = record.stored
                guard present.insert(session.info.id).inserted else { continue }
                let encoded = try SessionStore.Row.encoded(session)
                if let written = writtenRows[session.info.id], written.stored == encoded {
                    if written.position != position || written.pinned != record.info.pinned {
                        placed.append((session.info.id, position, record.info.pinned))
                    }
                } else {
                    put.append(SessionStore.Row(session, encoded: encoded, position: position, pinned: record.info.pinned))
                }
            }
            let removed = writtenRows.keys.filter { !present.contains($0) }.sorted()
            if !put.isEmpty || !placed.isEmpty || !removed.isEmpty {
                try store.write(put: put, placed: placed, removed: removed)
                for row in put { writtenRows[row.id] = row }
                for place in placed {
                    writtenRows[place.id]?.position = place.position
                    writtenRows[place.id]?.pinned = place.pinned
                }
                for id in removed { writtenRows[id] = nil }
            }
            if savingFailed {
                savingFailed = false
                lastError = nil
            }
        } catch {
            // Said in the menu, not swallowed: sessions that are not being
            // written down are lost at the next quit.
            savingFailed = true
            lastError = "Sessions are not being saved: \(error)"
        }
    }
}

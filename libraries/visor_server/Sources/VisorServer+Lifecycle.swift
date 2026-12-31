// Ending: a relaunch into another build, the agents stopped before a
// quit.

import ClaudeTranscript
import Foundation
import MessageCache
import VisorAgent
import VisorProtocol

extension VisorServer {
    /// Restarts the server, optionally installing `build` over this one
    /// first, and asks the new one to carry on `carrying`. Returns what went
    /// wrong, or nil — on success this process is on its way out. How it
    /// comes back is the platform's: an app is reopened, a command-line
    /// server starts its successor.
    @discardableResult
    public func relaunch(installing build: String?, carrying: [String]) -> String? {
        if let refusal = relaunchWatched() { return refusal }
        // The sessions that are mid-turn are written down as such: the flag
        // is what the next launch reads to know a reply is owed.
        for record in sessions where record.info.busy { record.interrupted = true }
        saveArchiveNow()
        // Empty means the default: everything that was running. A caller
        // that names sessions gets exactly those.
        if let problem = ServerPlatform.current.lifecycle.relaunch(installing: build, carrying: carrying.joined(separator: ",")) {
            return problem
        }
        endAsked = true
        Self.log("relaunching\(build.map { " into \($0)" } ?? "")")
        // Once the answer to whoever asked has gone out. The native
        // sessions' wrappers work on, and dial the next launch's driver.
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            await leaveAgents()
            ServerPlatform.current.lifecycle.terminate()
        }
        return nil
    }

    /// Why a restart or an update is refused now: an earlier one's watch
    /// still holds its lock (RelaunchWatchLock), or nil. Its holder counts
    /// only when it started when the lock says its watcher did: a live pid
    /// alone may be another process's since (NCH's check of #537).
    func relaunchWatched() -> String? {
        let text = try? String(contentsOf: RelaunchWatchLock.url, encoding: .utf8)
        let processes = ServerPlatform.current.processes
        guard let left = RelaunchWatchLock.remaining(text, now: Int(Date().timeIntervalSince1970),
                                                     isRunning: { processes.isRunning($0) },
                                                     started: { processes.startTime(of: $0) }) else { return nil }
        return Self.relaunchWatchedRefusal(left)
    }

    /// What a restart asked for during a watch is told.
    static func relaunchWatchedRefusal(_ seconds: Int) -> String {
        "An update is still being watched; try again in \(seconds) s."
    }

    /// Makes way, as a relaunch does, for whoever ends this process next
    /// (the server agent's launchd, stopping or restarting its job): what
    /// is running written down, and the native sessions' wrappers left
    /// working for the next server; the rest ended.
    public func stepAside() async {
        Self.log("stepping aside: the agents under agent-wrapper are left running")
        // A super compact stops where it stands, and carries on next time.
        haltSuperCompaction()
        await leaveAgents(soon: true)
    }

    /// Lets the native sessions' wrappers go on without this server, which
    /// is going for a restart: they dial the next launch's driver when this
    /// one's stream closes (visor#424: the relaunch told each to stop, and
    /// every session moved to a container ended). What is running is
    /// written down; anything else is ended. What a relaunch does in place
    /// of `endAll`.
    /// `soon`: launchd kills it in a minute, or in half of one.
    func leaveAgents(soon: Bool = false) async {
        await endOnce { await self.leaveAgentsNow(soon: soon) }
    }

    /// One end at a time, however many ways ask for it (a quit, a TERM, a
    /// relaunch): a second waits for the first's, in the times that has, so
    /// a container's disk being unmounted isn't cut short.
    private func endOnce(_ body: @escaping @MainActor () async -> Void) async {
        if let ending { return await ending.value }
        let task = Task { await body() }
        ending = task
        await task.value
        ending = nil
    }

    private func leaveAgentsNow(soon: Bool) async {
        nativeWrappers.stopWatching()
        for record in sessions where record.info.busy { record.interrupted = true }
        saveArchiveNow()
        for record in sessions { record.stopListening() }
        let containers = leaveContainers(soon: soon)
        let ending = sessions.filter { !$0.driven }.map { record in Task { await record.process.end(within: .seconds(4)) } }
        for task in ending { await task.value }
        for container in containers { await container.value }
        agentsEnded = true
    }

    /// The containers stopped, each on its own: their VMs end with this
    /// process, and one still running then has its disk mounted. What their
    /// agents' ends say isn't heard any more (containerAgentEnded): as
    /// written down before, their sessions carry on at the next start.
    private func leaveContainers(soon: Bool) -> [Task<Void, Never>] {
        leavingContainers = true
        let containers = [sessionsContainer, adminContainer].compactMap { $0 }
        guard !containers.isEmpty else { return [] }
        // Said for an update's watch, which gives it longer meanwhile. One
        // that can't be written costs that alone.
        let said = Self.stoppingContainersURL
        try? Data((Self.stoppingContainersWord + "\n").utf8).write(to: said, options: .atomic)
        let leaving = containers.map { container in Task { await container.leave(soon: soon) } }
        return [Task {
            for each in leaving { await each.value }
            try? FileManager.default.removeItem(at: said)
        }]
    }

    /// This launch's own word for that file: its process id, for whoever
    /// reads it, and a random one, as an id is reused: a file a crash left
    /// is never taken for a later process's, whatever id that has.
    public static let stoppingContainersWord = "\(ProcessInfo.processInfo.processIdentifier) \(UUID().uuidString)"

    /// There while this process stops its containers as it ends, its first
    /// line `stoppingContainersWord` (AppRelaunchWatch, `stopping`).
    public static var stoppingContainersURL: URL { rollbackNoteURL.deletingLastPathComponent().appendingPathComponent("stopping-containers") }

    /// A new limit for every session's agent and what it runs: each native
    /// session's wrapper's guard.
    func setAgentMemoryLimit(_ bytes: UInt64) {
        AgentChildren.memoryLimit = bytes
        for record in sessions where isDialIn(record) { (record.process as? HandingBackProcess)?.setMemoryLimit(bytes) }
    }

    /// Ends every session (the app is quitting). What was running is
    /// written down as running, so the next launch can carry it on: this is
    /// the record of the shutdown, however the app was quit. A driven
    /// session's agent isn't this computer's to end: it works on on its
    /// runner, and its wrapper dials back when the server is here again
    /// (Stop Agent, or ending the session, is how it is stopped).
    public func endAll() async {
        endAsked = true
        await endOnce { await self.endAllNow() }
    }

    /// The longest the app waits for its server's end before it goes all the
    /// same: more than a container's slowest stop (ContainerEngine.EndLimits:
    /// 220 seconds, and the moment its VM has to be gone).
    public static let quitLimit: Duration = .seconds(240)

    /// `endAll` for the app's own quit: given up on after `limit`, false then,
    /// so that nothing that hangs keeps the app from ending.
    @discardableResult
    public func endForQuit(within limit: Duration = quitLimit) async -> Bool {
        let (first, ended) = AsyncStream<Bool>.makeStream()
        Task {
            await endAll()
            ended.yield(true)
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            ended.yield(false)
        }
        defer { timer.cancel() }
        for await whole in first {
            if !whole { Self.log("warning: not all ended within \(limit), and Visor ends now") }
            return whole
        }
        return false
    }

    private func endAllNow() async {
        haltSuperCompaction()
        for record in sessions where record.info.busy { record.interrupted = true }
        saveArchiveNow()
        // What the agents say as they go is not heard: the record of the
        // shutdown is the one just written.
        for record in sessions { record.stopListening() }
        // Waited for, not merely asked: an agent that outlives the app
        // runs on with nobody at the other end of its pipes. All at once:
        // each has its own few seconds to go.
        let containers = leaveContainers(soon: false)
        let ending = sessions.filter { !$0.driven }.map { record in Task { await record.process.end(within: .seconds(4)) } }
        // The native sessions' wrappers end too: told to stop, then TERM
        // and KILL (VisorServer+NativeDialIn).
        for record in sessions where isDialIn(record) { record.process.stop() }
        await nativeWrappers.endAll(within: .seconds(4))
        for task in ending { await task.value }
        for container in containers { await container.value }
        agentsEnded = true
    }

    /// Ends the agents, then the app. The way to quit from the app's own
    /// code: the agents are gone before the app is asked to terminate, so
    /// it has nothing to wait for then.
    public func quit() {
        Task {
            await endAll()
            ServerPlatform.current.lifecycle.terminate()
        }
    }
}

// The native sessions' wrappers (VisorServer+NativeDialIn): each
// agent Visor starts itself on this computer under agent_protocol's
// agent-wrapper, by its id. Nothing claims them: the server makes each one
// (VisorServer+NativeDialIn) with its own token (a JWT for
// `visor.runner-agent` naming the session and the agent, as a container
// agent's), hands it over on the wrapper's standard input, and its wrapper
// dials the driver with it. The driver asks here whether a call's token is
// the agent's and which session it carries on (DrivenAgentDirectory). A
// wrapper outlives the server: the next launch places its agent again from
// the session's move (its id and process id), and its wrapper dials back.
// An agent let go (stopped, restarted, archived, ended) is told to stop by
// its session's process; if it hasn't ended within `releaseGrace` it's sent
// TERM, then KILL as long again after.

import Foundation
import VisorSystem

@MainActor
package final class NativeWrappers: DrivenAgentDirectory {
    /// A native session whose agent dials in: its move's runner
    /// (AgentJobMove.runsOn), and its wrappers' AGENT_RUNNER.
    package static let runsOn = "visor-native"
    /// How soon after its start an agent that ends is taken for one that
    /// didn't get going.
    static let quickEnd: TimeInterval = 60
    /// How many such ends in a row stop its session (it says why) rather
    /// than start it again.
    static let quickEndsAllowed = 3
    /// How long a wrapper an earlier launch left running has to dial back
    /// before its session's agent is started again.
    static let redialGrace: Duration = .seconds(45)

    /// One agent's wrapper.
    struct Placed {
        /// The session it carries on.
        let session: String
        /// When it was started (or, one an earlier launch started, placed
        /// again).
        let started: Date
        /// Its wrapper's process id, once started.
        var pid: Int32 = 0
        /// Wanted no more: its end starts nothing.
        var released = false
        /// What watches for its end.
        var watching: Task<Void, Never>?
    }

    private(set) var agents: [String: Placed] = [:]
    /// How many times in a row each session's agent ended soon after it
    /// started (quickEnd): reset by one that ran longer.
    var quickEnds: [String: Int] = [:]
    /// The server's tokens.
    let tokens: AgentTokens
    /// Whether a session is live (true), archived (false), or gone (nil).
    var liveSession: (String) -> Bool?
    /// The driver's address, as the wrappers dial it (VisorDriver's
    /// `Listening.url`, on loopback): nil until a driver serves the server,
    /// and no native session's agent dials in without one.
    package var driverURL: String?
    /// agent-wrapper's path: VISOR_AGENT_WRAPPER when set (a test's), else
    /// beside the agent host (a Mac app's Helpers; visor-server's folder on
    /// Linux). Nil where the system has neither.
    package var program: String? {
        if let set = ProcessInfo.processInfo.environment["VISOR_AGENT_WRAPPER"], !set.isEmpty { return set }
        // Beside the host's program, only when it is there to run: a build
        // without one (or a test's) starts no agent, and says so, rather
        // than starting a wrapper that isn't.
        guard let beside = SystemPlatform.current.agentHosts?.wrapperProgram,
              FileManager.default.isExecutableFile(atPath: beside) else { return nil }
        return beside
    }
    /// The shipped agent-wrapper's version (`program`'s), once read: nil
    /// until shippedVersion() has read it; .some(nil) when it couldn't be.
    private var shipped: String??
    /// What reads a wrapper program's version (`<program> --version`):
    /// a test's own instead.
    package var readVersion: @Sendable (String) async -> String? = { await NativeWrappers.version(of: $0) }
    /// How long an agent let go has to end before it's sent TERM (and, as
    /// long again after, KILL).
    package var releaseGrace: Duration = .seconds(10)
    package var now: () -> Date = { Date() }

    init(tokens: AgentTokens, liveSession: @escaping (String) -> Bool?) {
        self.tokens = tokens
        self.liveSession = liveSession
    }

    /// `agent` known as one of `session`'s, before its wrapper starts (it
    /// may dial in at once), or again after this server's start.
    func place(_ agent: String, session: String, pid: Int32 = 0) {
        agents[Self.key(agent)]?.watching?.cancel()
        agents[Self.key(agent)] = Placed(session: session, started: now(), pid: pid)
    }

    /// `agent`'s wrapper started as `pid`, watched by `watching`.
    func started(_ agent: String, pid: Int32, watching: Task<Void, Never>) {
        agents[Self.key(agent)]?.pid = pid
        agents[Self.key(agent)]?.watching = watching
    }

    /// `agent` gone (its wrapper ended, or didn't start): what was kept.
    func ended(_ agent: String) -> Placed? {
        agents.removeValue(forKey: Self.key(agent))
    }

    /// `agent` wanted no more: its end starts nothing, and if it hasn't
    /// ended within `after` (the release grace unless given) it's sent
    /// TERM, then KILL.
    func release(_ agent: String, after: Duration? = nil) {
        let id = Self.key(agent)
        guard agents[id] != nil, agents[id]?.released == false else { return }
        agents[id]?.released = true
        let grace = after ?? releaseGrace
        Task { [weak self] in
            for signal in [false, true] {
                try? await Task.sleep(for: grace)
                guard let pid = self?.agents[id]?.pid, pid > 0 else { return }
                let processes = SystemPlatform.current.processes
                if signal { processes.kill(pid) } else { processes.terminate(pid) }
            }
        }
    }

    /// Every agent of `session` let go.
    func release(session: String, after: Duration? = nil) {
        for (agent, placed) in agents where placed.session == session { release(agent, after: after) }
    }

    /// Waits until no agent of `session` that was let go still runs, for
    /// a next one that can't start beside it (Codex's, whose thread takes
    /// one writer at a time: a second is refused, and answers nothing). As long as
    /// letting go takes, KILL and all; false when one is there even then.
    func waitForLetGo(session: String) async -> Bool {
        let until = ContinuousClock.now + releaseGrace * 2 + .seconds(5)
        while isLeaving(session: session) {
            guard ContinuousClock.now < until else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// Whether an agent of `session`'s was let go and hasn't ended yet.
    func isLeaving(session: String) -> Bool {
        agents.values.contains { $0.session == session && $0.released }
    }

    /// Whether `session` has a wrapper running now (not let go).
    func runs(session: String) -> Bool {
        agents.values.contains { $0.session == session && !$0.released }
    }

    /// `session`'s agent that runs now (not let go), and its wrapper's
    /// process id (0 while it is being started).
    func running(session: String) -> (agent: String, pid: Int32)? {
        agents.first { $0.value.session == session && !$0.value.released }.map { ($0.key, $0.value.pid) }
    }

    /// The wrappers no longer watched (this launch is going, and leaves
    /// them working for the next): an end now is the next launch's to hear.
    func stopWatching() {
        for placed in agents.values { placed.watching?.cancel() }
    }

    /// Every wrapper ended, as a quit ends the agents: each was told to stop
    /// (its session's process); waited for within `deadline`, then TERM,
    /// then, a second on, KILL.
    func endAll(within deadline: Duration) async {
        let pids = agents.values.map(\.pid).filter { $0 > 0 }
        for id in agents.keys { agents[id]?.released = true }
        guard !pids.isEmpty, let hosting = SystemPlatform.current.agentHosts else { return }
        let processes = SystemPlatform.current.processes
        func waitFor(_ pids: [Int32], _ time: Duration) async -> [Int32] {
            let until = ContinuousClock.now + time
            var left = pids
            while !left.isEmpty, ContinuousClock.now < until {
                left = left.filter { hosting.wrapperEnded($0) == nil }
                if !left.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            }
            return left
        }
        var left = await waitFor(pids, deadline)
        for pid in left { processes.terminate(pid) }
        left = await waitFor(left, .seconds(1))
        for pid in left { processes.kill(pid) }
    }

    // MARK: - The shipped wrapper's version

    /// The version of the agent-wrapper this build ships (`program`), read
    /// once: nil when there is no program or it doesn't say one. A
    /// session's agent under an older one moves onto it
    /// (VisorServer+WrapperUpdate).
    package func shippedVersion() async -> String? {
        if let shipped { return shipped }
        let read: String? = if let program { await readVersion(program) } else { nil }
        shipped = .some(read)
        return read
    }

    /// The shipped version as read so far: nil until shippedVersion() has
    /// read it, or when it couldn't be.
    package var knownShippedVersion: String? { shipped ?? nil }

    /// What `program --version` says (agent-wrapper's "agent-wrapper
    /// 0.20.0"), within five seconds: nil when it says no version.
    @concurrent
    nonisolated static func version(of program: String) async -> String? {
        let until = ContinuousClock.now + .seconds(5)
        guard let ran = await Command.output(program, ["--version"], every: .milliseconds(100), stopping: { ContinuousClock.now > until }),
              ran.status == 0, !ran.stopped else { return nil }
        return parseVersion(ran.text)
    }

    /// The version in what `agent-wrapper --version` printed: its last
    /// word, when that is MAJOR.MINOR.PATCH.
    nonisolated static func parseVersion(_ printed: String) -> String? {
        guard let word = printed.split(whereSeparator: \.isWhitespace).last.map(String.init), numbers(word) != nil else { return nil }
        return word
    }

    /// Whether a wrapper of `version` is older than `shipped`, compared
    /// MAJOR.MINOR.PATCH by number (0.9.0 before 0.10.0); none said, or one
    /// that isn't a version, is older than any.
    nonisolated static func isOlder(_ version: String?, than shipped: String) -> Bool {
        guard let theirs = shipped.isEmpty ? nil : numbers(shipped) else { return false }
        guard let version, let ours = numbers(version) else { return true }
        return ours.lexicographicallyPrecedes(theirs)
    }

    /// MAJOR.MINOR.PATCH's numbers (a missing one is 0; anything after a
    /// `-` or `+` left out); nil for what isn't a version.
    private nonisolated static func numbers(_ version: String) -> [Int]? {
        let core = version.split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? ""
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard let number = Int(part), number >= 0 else { return nil }
            numbers.append(number)
        }
        return numbers + Array(repeating: 0, count: 3 - numbers.count)
    }

    // MARK: - DrivenAgentDirectory

    package func holds(_ agent: String) -> Bool {
        agents[Self.key(agent)] != nil
    }

    package func access(_ agent: String, bearers: [String], withinGrace: Bool, now: Date) -> DrivenAgentAccess {
        let id = Self.key(agent)
        guard let placed = agents[id] else { return .unknown }
        return tokens.access(ofAgent: id, session: placed.session, bearers: bearers, live: liveSession, now: now)
    }

    package func session(of agent: String) -> String {
        agents[Self.key(agent)]?.session ?? Self.key(agent)
    }

    /// None: its conversation is on this computer already, where its
    /// harness looks (the driver's Conversation sends nothing).
    package func conversation(of agent: String) -> (resume: String, cwd: String)? { nil }

    /// A new token for `agent`: an hour's, as its session.
    package func token(for agent: String) -> String {
        let id = Self.key(agent)
        return tokens.mint(.runnerAgent, session: session(of: id), agent: id)
    }

    package func expiry(of token: String) -> Date? {
        tokens.expiry(of: token)
    }

    package var tokenRefreshLead: TimeInterval { tokens.runnerAgentLifetime / 6 }

    /// Never: its session gets the servers this computer passes on, as a
    /// native session's agent always has.
    package func runsInContainer(_ agent: String) -> Bool { false }

    /// An agent's id as it's kept: in lower case.
    nonisolated static func key(_ agent: String) -> String {
        agent.lowercased()
    }
}

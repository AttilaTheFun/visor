// The container runner's agents (docs/containers.md, "Placing sessions"):
// each agent Visor starts itself in its Sessions container for a session
// placed there, by its id. Nothing claims them: the server makes each one
// (VisorServer+ContainerRunner) with its own token (a JWT for
// `visor.runner-agent` naming the session and the agent, as a runner's
// agent's), and its wrapper dials the driver with it. The driver asks here
// whether a call's token is the agent's, which session it carries on, and
// the conversation it was moved with (DrivenAgentDirectory). An agent let
// go (stopped, restarted, moved back, ended) is told to stop by its
// session's process; if it hasn't ended within `releaseGrace` it's sent
// TERM, then KILL as long again after.

import Foundation

/// Which of this computer's containers a session is placed in: its move's
/// runner (AgentJobMove.runsOn), and the container's name (its VM's, and
/// the lease its relay's header names). The server's own record of where
/// it put the session's agent, never the agent's word.
public enum PlacedContainer: String, CaseIterable, Sendable {
    case sessions = "visor-sessions"
    case admin = "visor-admin"

    /// As a sentence says it ("the Sessions container").
    package var named: String { self == .sessions ? "the Sessions container" : "the admin container" }
    /// As a sentence starts with it.
    package var Named: String { self == .sessions ? "The Sessions container" : "The admin container" }
    /// Its folder on the Visor volume, under Containers/.
    package var folder: String { self == .sessions ? "sessions" : "admin" }

    /// Whether `runsOn` names one of them, however it's written: a runner's
    /// kind no one but this server may give a move (a client's job, a
    /// runner's name, a move to a runner), as the admin container's would
    /// place a session where the admin credentials are attached.
    package static func isReserved(_ runsOn: String) -> Bool {
        let name = runsOn.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allCases.contains { $0.rawValue == name }
    }

    /// What a refusal of one says.
    package static func reservedRefusal(_ runsOn: String) -> String {
        "“\(runsOn.trimmingCharacters(in: .whitespacesAndNewlines))” is the name of one of this computer's own containers: "
            + "no job, runner or move names it."
    }
}

@MainActor
package final class ContainerRunner: DrivenAgentDirectory {
    /// A session placed in the Sessions container: its move's runner
    /// (AgentJobMove.runsOn), and its agents' AGENT_RUNNER (the container's
    /// name).
    package static let runsOn = PlacedContainer.sessions.rawValue
    /// How soon after its start an agent that ends is taken for one that
    /// didn't get going.
    static let quickEnd: TimeInterval = 60
    /// How many such ends in a row stop its session (it says why) rather
    /// than start it again.
    static let quickEndsAllowed = 3

    /// How long after each failed start in a row the next is tried; after
    /// the last, its session stops and says why.
    package var startRetries: [Duration] = [.seconds(5), .seconds(30), .seconds(120)]

    /// One agent in the container.
    struct Placed {
        /// The session it carries on.
        let session: String
        /// The conversation its session moved in with, and where that was
        /// here (the driver's Conversation sends it).
        let resume: String
        let cwd: String
        /// When it was started.
        let started: Date
        /// The container it was started in: the server's record, what a
        /// credential for its container is given by (never its word).
        var container: PlacedContainer = .sessions
        /// Its process in the container, once started.
        var run: (any ContainerAgentRun)?
        /// Wanted no more: its end starts nothing.
        var released = false
    }

    private(set) var agents: [String: Placed] = [:]
    /// How many times in a row each session's agent ended soon after it
    /// started (quickEnd): reset by one that ran longer.
    var quickEnds: [String: Int] = [:]
    /// How many starts in a row have failed, by session (startRetries).
    var failedStarts: [String: Int] = [:]
    /// The sessions whose agents wait for the container to be given (a
    /// server's start: its engine comes after its sessions are read).
    var waiting: Set<String> = []
    /// The server's tokens.
    let tokens: AgentTokens
    /// Whether a session is live (true), archived (false), or gone (nil).
    var liveSession: (String) -> Bool?
    /// The harness its agents run ("claude"; "echo" for a test without a
    /// model): the driver's, as its jobs have it.
    package var harness = "claude"
    /// How long an agent let go has to end before it's sent TERM (and, as
    /// long again after, KILL).
    package var releaseGrace: Duration = .seconds(10)
    package var now: () -> Date = { Date() }

    init(tokens: AgentTokens, liveSession: @escaping (String) -> Bool?) {
        self.tokens = tokens
        self.liveSession = liveSession
    }

    /// `agent` known as one of `session`'s, before it's started: its
    /// wrapper may dial in as soon as it starts.
    func place(_ agent: String, session: String, resume: String, cwd: String, in container: PlacedContainer = .sessions) {
        agents[Self.key(agent)] = Placed(session: session, resume: resume, cwd: cwd, started: now(), container: container)
    }

    /// The container `agent` was started in by this server; nil for an
    /// agent it didn't start.
    package func container(of agent: String) -> PlacedContainer? {
        agents[Self.key(agent)]?.container
    }

    /// `agent`'s process, once started.
    func started(_ agent: String, run: any ContainerAgentRun) {
        agents[Self.key(agent)]?.run = run
    }

    /// `agent` gone (it ended, or didn't start): what was kept of it.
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
            for signal: Int32 in [15, 9] {
                try? await Task.sleep(for: grace)
                guard let run = self?.agents[id]?.run else { return }
                await run.signal(signal)
            }
        }
    }

    /// Every agent of `session` let go (it's moving back, ended or
    /// archived).
    func release(session: String, after: Duration? = nil) {
        waiting.remove(session)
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

    /// Whether an agent started in `container` before `since` (seconds since
    /// 1970) isn't known to have ended.
    func hasAgent(in container: PlacedContainer, startedBefore since: Double) -> Bool {
        agents.values.contains { $0.container == container && !$0.released && $0.started.timeIntervalSince1970 < since }
    }

    /// Whether `agent` was started in a container and isn't known to have ended.
    func runs(_ agent: String) -> Bool { agents[Self.key(agent)] != nil }

    /// The agents running now (not let go), by session.
    var runningSessions: Set<String> {
        Set(agents.values.filter { !$0.released }.map(\.session))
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

    package func takesMemory(_ agent: String) -> Bool { container(of: agent) != .admin }

    package func conversation(of agent: String) -> (resume: String, cwd: String)? {
        agents[Self.key(agent)].map { ($0.resume, $0.cwd) }
    }

    /// A new token for `agent`: an hour's, as its session.
    package func token(for agent: String) -> String {
        let id = Self.key(agent)
        return tokens.mint(.runnerAgent, session: session(of: id), agent: id)
    }

    package func expiry(of token: String) -> Date? {
        tokens.expiry(of: token)
    }

    // MARK: - The MCP pass-through

    /// A token for `agent`'s calls to agent-proxy's MCP pass-through, which
    /// its harness asks its wrapper's stream for (DrivenMCP): as its
    /// session, for MCP alone, so it can't Connect as the agent, and for as
    /// long as its agent may run (AgentTokens.passThroughLifetime: Claude
    /// keeps the headers it's given for the connection), its agent's end
    /// ending it sooner (passThroughSession). Nil for an agent not running
    /// here (gone, or let go).
    package func passThroughToken(for agent: String, now: Date = Date()) -> String? {
        let id = Self.key(agent)
        guard let placed = agents[id], !placed.released else { return nil }
        let token = tokens.mint(.runnerAgent, session: placed.session, agent: id, scope: [.mcp], lifetime: tokens.passThroughLifetime,
                                now: now)
        return token.isEmpty ? nil : token
    }

    /// The session a call to the MCP pass-through acts as, when `token` is
    /// one of this runner's agents' own: this server's, for
    /// `visor.runner-agent`, unexpired, allowed MCP, naming an agent that
    /// runs here now (not let go) and that agent's session, which is live.
    /// Nil for any other: another server's, forged, expired, a native
    /// session's, another session's, or one of an agent that has gone.
    package func passThroughSession(for token: String, now: Date = Date()) -> String? {
        passThroughAgent(for: token, now: now)?.session
    }

    /// The same, with the agent the token names (verified: one this runner
    /// placed, not let go, its session live) and the container it was placed
    /// in: what the admin container's calls are known by (AdminMCP).
    package func passThroughAgent(for token: String, now: Date = Date()) -> (session: String, agent: String, container: PlacedContainer)? {
        guard let parts = JWT.parts(of: token), let named = try? JSONDecoder().decode(AgentTokenClaims.self, from: parts.payload),
              let agent = named.agent else { return nil }
        let id = Self.key(agent)
        guard let placed = agents[id], !placed.released,
              case .success(let claims) = tokens.verify(token, as: .runnerAgent, agent: id, scope: .mcp, now: now),
              claims.sub == placed.session, liveSession(claims.sub) == true else { return nil }
        return (claims.sub, id, placed.container)
    }

    package var tokenRefreshLead: TimeInterval { tokens.runnerAgentLifetime / 6 }

    /// Always: the container is the agent's sandbox, and its session gets
    /// Visor's own MCP tools alone from the driver (the servers passed on
    /// come from agent-proxy's pass-through: passThroughToken).
    package func runsInContainer(_ agent: String) -> Bool { true }

    /// An agent's id as it's kept: in lower case, however its wrapper
    /// spells it back.
    nonisolated static func key(_ agent: String) -> String {
        agent.lowercased()
    }
}

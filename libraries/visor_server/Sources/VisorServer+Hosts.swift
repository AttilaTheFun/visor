// Agents that outlive the server: each runs under a host of its own
// (HostedChild), so a restart or an update of the server leaves it
// working. Going for a restart, the server lets its hosts go and writes
// down where each listens and what it last heard; the next launch connects
// to each again and is sent what it missed. A plain quit still ends them.

import Foundation
import VisorAgent
import VisorProtocol

extension VisorServer {
    /// Picks up the agent an earlier launch left under `host`. Gone — the
    /// host ended, or the computer restarted — the session is as a restart
    /// left it: an agent that outlived its host is ended, and a turn that
    /// was in flight is carried on.
    func pickUp(_ record: SessionRecord, host: StoredHost, agentPID: Int32?, resume: String?) async {
        defer { record.leftHost = nil }
        if let hosting = ServerPlatform.current.agentHosts, let hostable = record.process as? HostableProcess,
           let child = await HostedChild.attach(socket: host.socket, from: host.line, hosting: hosting) {
            if !record.isBound { bind(record) }
            hostable.adopt(child, carried: host.carried ?? [:])
            // Started by a build that gave every agent the shared token, or
            // each session a random one (0.60, 0.61): it is taken from this
            // session alone until this agent is gone.
            if host.ownToken != true {
                record.sharedTokenChild = child
            } else if host.jwt != true {
                record.randomTokenChild = child
            }
            child.limit(AgentChildren.memoryLimit)
            // Its file is followed from now, as an agent started here has
            // its followed once it names its session: where the
            // conversation stands is kept up with while the agent works.
            record.followFile()
            Self.log("picked up the agent of \(record.info.title) (\(record.info.id))")
            // Still working on the turn it had when the last launch went:
            // it says when that ends, as ever (unless what it said was
            // more than its host keeps, and the end may be among it).
            if record.interrupted, child.isRunning, !child.missedLines { broadcast(record.apply(.busy(true)), session: record) }
            // What it ran in the background is as the last launch left it,
            // with what its host kept of what it said since; past that,
            // not known until it says its list again.
            if child.missedLines { record.backgroundKnown = false }
            record.turnPickedUp = record.interrupted && child.isRunning
        } else {
            if let agentPID { await Self.endOrphan(pid: agentPID, resume: resume) }
            if record.interrupted, !record.info.archived { pendingResumes.append(record.info.id) }
            record.backgroundEnded()
        }
        recheckSubagents(of: record)
        release(record)
        if listening { resumePending() }
        broadcastSessions()
    }

    /// Lets every hosted agent go on without this server, which is going
    /// for a restart, and writes down where each is; ends the rest, but for
    /// driven sessions' agents: those run on their runners, and their
    /// wrappers dial the next launch's driver when this one's stream
    /// closes (visor#424: the relaunch told each to stop, and every
    /// session moved to a container ended). What a relaunch does in place
    /// of `endAll`.
    func leaveAgents() async {
        // No more is heard from the hosts, so what is written down is
        // where each next launch picks up; a moment for what is already
        // on its way to be taken.
        let leaving = sessions.filter { ($0.process as? HostableProcess)?.hostedChild != nil }
        // The native sessions' wrappers work on, and dial the next launch:
        // their ends are its to hear.
        nativeWrappers.stopWatching()
        for record in leaving { (record.process as? HostableProcess)?.hostedChild?.detach() }
        try? await Task.sleep(for: .milliseconds(200))
        for record in sessions where record.info.busy { record.interrupted = true }
        saveArchiveNow()
        for record in sessions { record.stopListening() }
        let ending = sessions.filter { record in !record.driven && !leaving.contains { $0 === record } }
            .map { record in Task { await record.process.end(within: .seconds(4)) } }
        for task in ending { await task.value }
        agentsEnded = true
    }

    /// Whether agents run under hosts of their own: VISOR_DETACH_AGENT_HOST
    /// when it is set (0, false, no or off is off; anything else is on),
    /// else the setting — on unless turned off — on a system that has a
    /// host.
    static func detachesAgents(_ settings: ServerSettings, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if let given = detachingSet(in: environment) { return given }
        return settings.detachAgents && ServerPlatform.current.agentHosts != nil
    }

    /// What VISOR_DETACH_AGENT_HOST says, when it is set: the setting is
    /// then shown as set there.
    public static func detachingSet(in environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool? {
        guard let given = environment["VISOR_DETACH_AGENT_HOST"]?.trimmingCharacters(in: .whitespaces).lowercased(), !given.isEmpty else { return nil }
        return !["0", "false", "no", "off"].contains(given)
    }

    /// Agents from here on are started as the server is set; a server set
    /// to detach them that cannot says so, in its menu and its log, rather
    /// than starting them some other way.
    func applyAgentDetaching() {
        let detach = Self.detachesAgents(settings)
        AgentChildren.detach = detach
        guard detach else {
            Self.log("agents run as the server's own children")
            return
        }
        if let problem = AgentChildren.hostProblem() {
            lastError = AgentChildren.undetachable(problem)
            Self.log("agents cannot be detached: \(problem)")
        } else {
            Self.log("agents run apart from the server, under \(ServerPlatform.current.agentHosts?.program ?? "their hosts")")
        }
    }

    /// A new limit for every session's agent and what it runs.
    func setAgentMemoryLimit(_ bytes: UInt64) {
        AgentChildren.memoryLimit = bytes
        for record in sessions { (record.process as? HostableProcess)?.hostedChild?.limit(bytes) }
        // A native session under agent-wrapper: its wrapper's guard.
        for record in sessions where isDialIn(record) { (record.process as? HandingBackProcess)?.setMemoryLimit(bytes) }
    }
}

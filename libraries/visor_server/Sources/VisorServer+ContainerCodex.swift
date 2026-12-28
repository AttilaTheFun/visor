// Codex in the Sessions container (docs/containers.md, "Codex"): a session
// started there with Codex runs agent_protocol's wrapper with its `codex`
// harness (`codex app-server`), as a native Codex session's dial-in does.
// Its Codex folder is on Sessions (`CODEX_HOME=<Sessions>/.codex`), beside
// the container's Claude folder, so its sign-in and its threads survive the
// container, and are the container's own, never this computer's ~/.codex.
// Like Claude there, it has gh's placeholder token and agent-proxy's
// authorities, and it says it's in a container, so the wrapper gives it
// Codex's full access there (the container is its sandbox).
//
// Moving a Codex session carries its thread's rollout, the one file Codex
// keeps a thread in (`sessions/<year>/<month>/<day>/rollout-<stamp>-<id>.jsonl`),
// between this computer's Codex folder and the container's, at the same
// place under each: in, before its agent there starts; back, once its agent
// there has ended. The wrapper's own hand-over and hand-back carry Claude's
// files alone, so the server copies it, as both folders are on this
// computer's disks.

import Foundation
import VisorAgent
import VisorProtocol

extension VisorServer {
    /// The agents every Sessions container can run, whose sessions can move
    /// in and back too (Antigravity, once installed: containerAgentsNow).
    nonisolated static let containerAgents: [AgentKind] = [.claude, .codex]

    /// The harness a container agent for `agent` runs: its own; else the
    /// runner's (Claude's, or a test's).
    nonisolated static func containerHarness(for agent: AgentKind, runner: String) -> String {
        agent != .claude && runner == "claude" ? agent.rawValue : runner
    }

    /// The environment of `agent`'s harness in the container, its Claude or
    /// Codex folder on the Sessions volume at `sessions`.
    nonisolated static func containerAgentEnvironment(_ agent: AgentKind, sessions: String, git: ContainerGitIdentity? = nil,
                                                      by route: AgentRoute? = nil) -> [String: String] {
        let own = switch agent {
        case .codex: containerCodexEnvironment(sessions: sessions, git: git)
        case .antigravity: containerAntigravityEnvironment(sessions: sessions, git: git)
        case .claude, .unavailable: containerClaudeEnvironment(sessions: sessions, git: git)
        }
        return own.merging(route.map(containerRouteEnvironment) ?? [:]) { _, route in route }
    }

    /// Codex's environment in the container: its folder on Sessions, gh's
    /// placeholder, agent-proxy's authorities, git's identity when given,
    /// and that it runs in a container.
    nonisolated static func containerCodexEnvironment(sessions: String, git: ContainerGitIdentity? = nil) -> [String: String] {
        ["CODEX_HOME": containerCodexFolder(sessions: sessions),
         "GH_TOKEN": containerGitHubPlaceholder,
         "NODE_EXTRA_CA_CERTS": containerAuthoritiesInGuest,
         "AGENT_IN_CONTAINER": "1"].merging(git?.environment ?? [:]) { kept, _ in kept }
    }

    /// The container's Codex folder (CODEX_HOME), on the Sessions volume at
    /// `sessions` (the guest's path).
    nonisolated static func containerCodexFolder(sessions: String) -> String { sessions + "/.codex" }

    /// The container's Codex folder made, where it isn't (Codex refuses a
    /// CODEX_HOME that isn't there), at its host's path: only its owner's.
    func makeContainerCodexFolder(in container: any SessionsContainer, sessions: String) {
        let host = container.onHost(Self.containerCodexFolder(sessions: sessions))
        guard !FileManager.default.fileExists(atPath: host) else { return }
        do {
            try FileManager.default.createDirectory(atPath: host, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            Self.log("container: the Codex folder \(host) couldn't be made: \(error)")
        }
    }


    /// Why Codex's thread couldn't be carried.
    struct CodexCarryProblem: Error, LocalizedError {
        let why: String
        var errorDescription: String? { why }
    }

    /// Codex's thread `thread` copied from the Codex folder `from` to the
    /// same place under `to`, replacing what was there: only a rollout
    /// Codex named (SessionCatalog.isCodexRollout), a plain file, under
    /// `from`'s `sessions/<year>/<month>/<day>/`; folders made 0700, the
    /// file 0600, written beside and renamed into place. Where it went.
    @discardableResult
    nonisolated static func carryCodexThread(_ thread: String, from: URL, to: URL) throws -> URL {
        guard SessionCatalog.isConversationID(thread) else { throw CodexCarryProblem(why: "“\(thread)” isn't a Codex thread's id") }
        guard let rollout = SessionCatalog.codexRollout(id: thread, in: from) else {
            throw CodexCarryProblem(why: "Codex's thread \(thread) isn't in \(from.path)")
        }
        let files = FileManager.default
        guard (try? files.attributesOfItem(atPath: rollout.path))?[.type] as? FileAttributeType == .typeRegular else {
            throw CodexCarryProblem(why: "\(rollout.path) isn't a plain file")
        }
        let base = from.standardizedFileURL.pathComponents, parts = rollout.standardizedFileURL.pathComponents
        guard parts.count == base.count + 5, Array(parts.prefix(base.count)) == base else {
            throw CodexCarryProblem(why: "\(rollout.path) isn't where Codex keeps a thread")
        }
        let place = Array(parts.suffix(5))
        let digits = { (part: String, count: Int) in part.count == count && part.allSatisfy { $0.isASCII && $0.isNumber } }
        guard place[0] == "sessions", digits(place[1], 4), digits(place[2], 2), digits(place[3], 2) else {
            throw CodexCarryProblem(why: "\(rollout.path) isn't where Codex keeps a thread")
        }
        let folder = place.dropLast().reduce(to) { $0.appendingPathComponent($1, isDirectory: true) }
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = folder.appendingPathComponent(place[4], isDirectory: false)
        let staged = folder.appendingPathComponent("." + place[4] + ".visor-carry", isDirectory: false)
        try? files.removeItem(at: staged)
        try files.copyItem(at: rollout, to: staged)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        // Renamed over what was there, as Codex writes it (replaceItemAt
        // keeps the old file's attributes on Linux).
        guard rename(staged.path, target.path) == 0 else {
            try? files.removeItem(at: staged)
            throw CodexCarryProblem(why: "\(target.path) couldn't be written (errno \(errno))")
        }
        return target
    }

    /// This computer's Codex folder (CODEX_HOME, else ~/.codex).
    nonisolated static var hostCodexFolder: URL? { SessionCatalog.agentFolder(.codex) }

    /// The container's Codex folder at its host's path.
    func containerCodexFolderOnHost(_ container: any SessionsContainer) -> URL? {
        guard let sessions = container.sharedFolders.first else { return nil }
        return URL(fileURLWithPath: container.onHost(Self.containerCodexFolder(sessions: sessions)), isDirectory: true)
    }

    /// Move Back for a Codex session in the Sessions container: its agent
    /// there ended (waited for, up to twice the runner's grace before it's
    /// sent TERM), its thread copied back into
    /// this computer's Codex folder, and it carries on here from it. Its
    /// thread not copied, it carries on from where it was before it moved.
    func bringCodexBack(_ record: SessionRecord, resume: String, cwd: String, why: String, loud: Bool) async {
        let id = record.info.id
        record.process.stop()
        containerRunner.release(session: id)
        let clock = ContinuousClock(), deadline = clock.now + containerRunner.releaseGrace * 2
        while containerRunner.runningSessions.contains(id), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        var problem: String?
        if let container = sessionsContainer, let from = containerCodexFolderOnHost(container), let to = Self.hostCodexFolder {
            do {
                try Self.carryCodexThread(resume, from: from, to: to)
            } catch {
                problem = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
        } else {
            problem = "the container's Codex folder isn't here"
        }
        guard session(id) === record, record.driven else { return }
        bringBack(record, resume: resume, cwd: cwd, why: why, loud: loud, handedBack: problem == nil, notReturned: problem)
    }

    /// The pass-through's servers a container's Codex is given: those a
    /// container's agents are (agent-proxy's NativeMCPProxy.containerServers,
    /// which a test holds this to).
    public nonisolated static let containerCodexServed: Set<String> = ["nimbus", "nimbus-devices"]

    /// The variable Codex reads its pass-through token from (its
    /// `bearer_token_env_var`): the agent's own token for agent-proxy's MCP
    /// pass-through, for MCP alone, ending with its agent.
    nonisolated static let containerMCPTokenVariable = "VISOR_MCP_TOKEN"

    /// Codex's further MCP servers in the container (AgentSpec.mcp_servers,
    /// agent_protocol 0.18.0): what the container's Claude is told of
    /// (MacSessionsContainer's ContainerClaudeMCP): each pass-through server
    /// it's given, and agent-proxy's MCP entries for the Sessions container
    /// (where Nimbus is, once the pass-through's upstreams have become
    /// entries); each at its URL there, its bearer from
    /// `containerMCPTokenVariable`.
    nonisolated static func containerCodexMCPServers(_ settings: AgentProxySettings?) -> [String: [String: String]] {
        var urls: [String: String] = [:]
        for (name, url) in containerMCPServers(settings) where containerCodexServed.contains(name) { urls[name] = url }
        for (name, url) in containerMCPEntries(settings, lease: AgentProxySettings.sessionsLease) { urls[name] = url }
        return urls.mapValues { ["type": "http", "url": $0, "bearerTokenEnvVar": containerMCPTokenVariable] }
    }
}

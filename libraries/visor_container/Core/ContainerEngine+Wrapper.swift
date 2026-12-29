// A session's agent in the Sessions container (step 4 places sessions
// there; this is what runs one): agent_protocol's agent-wrapper, from Visor's
// Linux programs at /opt/visor/bin, exec'd with the environment a runner
// gives it (agent_protocol's README; Shireworks' runner's
// AgentRunner.environment and ExecAgentHost) in the session's working
// folder, logging to `logs/<session>.log`:
//
// - AGENT_ID `<id>@<dispatcher>`, AGENT_JOB (the job's JSON, with its
//   driverURL), AGENT_RUNNER, and AGENT_DISPATCHER_URL when it reports;
// - AGENT_DRIVER_URL http://127.0.0.1:7434: relay-client's forward on the
//   guest's loopback to the driver link, so the same as on the Mac and
//   never through agent-proxy;
// - the agent's JWT on the wrapper's standard input, AGENT_TOKEN_FD=0
//   (agent_protocol#17): the exec writes it and closes the input, and the
//   wrapper reads it to the end. Never in an environment (whose start any
//   process of the user reads, at /proc/<pid>/environ: the agents all run
//   as root), AGENT_JOB, argv or a file;
// - AGENT_SESSIONS_DIR, Sessions (a job with no folder works in
//   `<Sessions>/Claude/<id>`), and AGENT_SOURCES_DIR when given;
// - AGENT_OWN_GROUP, the session's id: the wrapper makes a control group of
//   the session's own (`/sys/fs/cgroup/session-<id>`), so sessions share the
//   CPUs evenly and each is held to its memory (AGENT_JOB's `memoryLimit`);
// - TMPDIR /tmp: the wrapper's MCP socket (agent-mcp-*/mcp.sock, which
//   `agent-wrapper mcp` reaches through AGENT_MCP_SOCKET, set by the
//   wrapper for its harness) on the guest's own disk, not on Sessions'
//   virtiofs share; HOME /root (the image says none, and the processes run
//   as root);
// - AGENT_WRAPPER_CLAUDE and AGENT_WRAPPER_CODEX only for a stand-in, or a
//   version a person chose (ContainerEngine+AgentPrograms, set by the exec):
//   otherwise they're the image's, on its PATH, which the exec keeps;
// - `--skip-permissions` unless the job says it asks (skipPermissions
//   false), as Shireworks' container runner does: the container is the
//   agent's sandbox (IS_SANDBOX=1 in the image).

import Foundation
import VisorProtocol

extension ContainerEngine {
    /// The variables the wrapper's contract is made of: a session's own
    /// `environment` never sets these.
    public static let wrapperContract: Set<String> = [
        "AGENT_ID", "AGENT_JOB", "AGENT_DISPATCHER_URL", "AGENT_DRIVER_URL", "AGENT_RUNNER", "AGENT_TOKEN", "AGENT_TOKEN_FD",
        "AGENT_TOKEN_FILE", "AGENT_SESSIONS_DIR", "AGENT_SOURCES_DIR", "AGENT_WRAPPER_CLAUDE", "AGENT_WRAPPER_CODEX", "AGENT_MCP_SOCKET",
        "AGENT_OWN_GROUP",
    ]

    /// `session`'s agent-wrapper started in the container (started first
    /// if it isn't running). Its working folder, when it's under a shared
    /// folder, is made on the Mac first (at the host's path of it), as the
    /// exec starts in it.
    public func startWrapper(session: ContainerSession) async throws -> ContainerExecution {
        let configuration = context.configuration()
        let request = Self.wrapperExec(session, sessions: context.sessions, checkouts: configuration.checkouts)
        if let folder = request.workingDirectory, let onHost = sharedFolderPairs(configuration).host(forGuest: folder) {
            try FileManager.default.createDirectory(atPath: onHost, withIntermediateDirectories: true)
        }
        return try await exec(request)
    }

    /// What `startWrapper` runs: agent-wrapper's argv, its environment over
    /// the image's, its token as its standard input, and its working folder
    /// (the session's, where it's under Sessions or the checkouts' folder,
    /// the guest seeing it at the same path; else the image's, and the
    /// wrapper makes the folder).
    public nonisolated static func wrapperExec(_ session: ContainerSession, sessions: String,
                                               checkouts: String? = nil) -> ContainerExec {
        var environment = session.environment.filter { !wrapperContract.contains($0.key) }
        environment["HOME"] = environment["HOME"] ?? "/root"
        environment["TMPDIR"] = "/tmp"
        environment["AGENT_ID"] = "\(session.id)@\(session.dispatcherURL)"
        environment["AGENT_JOB"] = session.jobJSON(driverURL: driverURL)
        environment["AGENT_DRIVER_URL"] = driverURL
        environment["AGENT_RUNNER"] = session.runner
        environment["AGENT_SESSIONS_DIR"] = sessions
        if let reportsTo = session.reportsTo, !reportsTo.isEmpty { environment["AGENT_DISPATCHER_URL"] = reportsTo }
        if let sources = session.sourcesDirectory, !sources.isEmpty { environment["AGENT_SOURCES_DIR"] = sources }
        if let group = session.group, !group.isEmpty { environment["AGENT_OWN_GROUP"] = group }
        var input: Data?
        if let token = session.token, !token.isEmpty {
            environment["AGENT_TOKEN_FD"] = "0"
            input = Data(token.utf8)
        }
        if let claude = session.claudeProgram, !claude.isEmpty { environment["AGENT_WRAPPER_CLAUDE"] = claude }
        let flags = session.skipPermissions == false ? [] : ["--skip-permissions"]
        let folder = session.workingDirectory.flatMap { folder in
            [sessions, checkouts].compactMap { $0 }.contains { Self.isInside(folder, $0) } ? folder : nil
        }
        return ContainerExec(id: session.id, arguments: [agentWrapper] + flags, environment: environment, workingDirectory: folder, input: input)
    }

    /// Whether `path` is `folder` or under it, with no `..` to leave it.
    nonisolated static func isInside(_ path: String, _ folder: String) -> Bool {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return false }
        let base = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        return path == base || path.hasPrefix(base + "/")
    }
}

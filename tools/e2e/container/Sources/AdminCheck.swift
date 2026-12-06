// `--admin`: the admin container's isolation, checked on a real guest
// booted from this build (docs/containers.md, "The admin area"; the approve
// route doesn't merge until these pass, the output pasted in its PR):
//
// 0. Control, in a Sessions container (no managed settings): `claude -p`
//    with a SessionStart hook planted in its Claude folder's settings.json
//    runs it (the hook's marker file appears). Without this, a hook's not
//    running in the admin guest would prove nothing.
// Each claude run counts only once claude is shown to have started there:
// agent-proxy saw that container reach api.anthropic.com while it ran (a
// claude with no credential still asks, and is refused), and its exit status
// and first lines are said. A hook not run by a claude that didn't start
// proves nothing: that check is "inconclusive", and fails.
//
// 1. In the admin guest (named visor-admin, its own layout folder, sharing
//    only its admin area, with Visor's managed Claude settings and
//    CLAUDE.md read-only at /etc/claude-code): `claude` reads the managed
//    settings, and SessionStart hooks planted after the boot (as an approved
//    session could) in ~/.claude/settings.json (CLAUDE_CONFIG_DIR's) and in
//    a project's .claude/settings.json don't run.
// 2. In a clone in the admin area, with the admin agents' git environment
//    (core.hooksPath=/dev/null, core.fsmonitor=false over any repository's):
//    after `git config core.hooksPath .githooks` in it, `git config
//    core.hooksPath` still says /dev/null, and a planted pre-commit hook
//    doesn't run on a commit.
// 3. /Volumes/Sessions and /Volumes/Sources aren't there in the guest, and
//    /etc/claude-code can't be written, even as root.

import Foundation
import Synchronization
import VisorAgentProxyHost
import VisorContainer
import VisorContainerCore
import VisorProtocol
import VisorServer

extension ContainerCheck {
    /// The admin area: `--admin-area`, else the run's own folder in /tmp
    /// (never under Sessions or Sources, which the guest mustn't see).
    var adminArea: URL { options.adminArea ?? scratch.root.appendingPathComponent("Admin", isDirectory: true) }

    func adminChecks(relayPort port: Int, secrets: MemorySecrets, driverPort: Int, _ checks: inout Checks) async throws {
        let images = ContainerizationBackend()
        let area = adminArea.appendingPathComponent("visor-e2e-\(scratch.id)", isDirectory: true)
        try FileManager.default.createDirectory(at: area, withIntermediateDirectories: true)
        defer { if !options.keep { try? FileManager.default.removeItem(at: area) } }

        // 0. The control, in a Sessions container.
        let sessionsToken = secrets.get(AgentProxySettings.secretKey(AgentProxySettings.relayTokenName))
        let sessionsLayout = scratch.layout
        let plain = ContainerEngineConfiguration(enabled: true, cpus: options.cpus, memoryGiB: options.memoryGiB, idleMinutes: 30,
                                                 image: options.image, relayPort: port)
        let control = ContainerEngine(context: ContainerEngine.Context(
            host: .current, locate: { sessionsLayout }, linuxPrograms: options.linux, version: "e2e-\(scratch.id)", sessions: scratch.sessions.path,
            relaySocket: scratch.relaySocket, relayToken: { sessionsToken }, driverPort: driverPort, assets: images,
            backend: ContainerizationMachines(images: images), configuration: { plain }, log: { Self.say($0) }))
        let controlStatus = await control.start()
        checks.record("control: a Sessions container boots", controlStatus.state == .running)
        var controlRan = false
        if controlStatus.state == .running {
            let claude = scratch.sessions.appendingPathComponent(".claude-control", isDirectory: true)
            let run = await hookRuns(control, lease: ContainerEngine.name, claudeFolder: claude.path,
                                     project: scratch.sessions.appendingPathComponent("control").path,
                                     marker: scratch.sessions.appendingPathComponent("control-marker").path, inUserSettings: true)
            controlRan = run.ran && run.claudeStarted
            checks.record("control: without managed settings, claude starts and a SessionStart hook planted in its settings.json runs",
                          controlRan)
        }
        _ = await control.stop()

        // The admin guest, as Visor.app makes it.
        let adminToken = secrets.get(AgentProxySettings.secretKey(AgentProxySettings.relayTokenName(lease: AgentProxySettings.adminLease)))
        checks.record("agent-proxy made the admin lease's own relay token", adminToken != nil && adminToken != sessionsToken)
        let adminLayout = ContainerLayout(root: scratch.layout.root, container: ContainerLayout.admin)
        let claudeFolder = VisorServer.containerClaudeFolder(sessions: area.path)
        var admin = ContainerEngineConfiguration(enabled: true, cpus: options.cpus, memoryGiB: options.memoryGiB, idleMinutes: 30,
                                                 image: options.image, relayPort: port,
                                                 claudeMCP: ContainerClaudeMCP(folder: claudeFolder, servers: [:], strict: true))
        admin.managedClaude = ContainerManagedClaude(instructions: VisorServer.adminClaudeInstructions(admin: area.path), userFolder: claudeFolder)
        let adminConfiguration = admin
        let engine = ContainerEngine(context: ContainerEngine.Context(
            name: ContainerEngine.adminName, host: .current, locate: { adminLayout }, linuxPrograms: options.linux,
            version: "e2e-\(scratch.id)", sessions: area.path,
            relaySocket: scratch.root.appendingPathComponent("run/relay-a.sock"), relayToken: { adminToken },
            driverSocket: scratch.root.appendingPathComponent("run/driver-a.sock"), driverPort: driverPort, assets: images,
            backend: ContainerizationMachines(images: images), configuration: { adminConfiguration }, log: { Self.say($0) }))
        defer { if !options.keep { try? FileManager.default.removeItem(at: adminLayout.ownFolder) } }
        let status = await engine.start()
        checks.record("the admin guest boots (visor-admin, its relay framed with its own lease's token)", status.state == .running)
        guard status.state == .running else {
            for error in status.errors { Self.say("  error: \(error)") }
            Self.say("boot log: \(Self.tail(adminLayout.bootLog))")
            return
        }

        // 3. What the guest sees.
        for path in ["/Volumes/Sessions", "/Volumes/Sources"] {
            let seen = await exec(engine, "absent-\(path.split(separator: "/").last ?? "")", ["/bin/sh", "-c", "test -e \(path) && echo there || echo absent"])
            checks.record("3. \(path) isn't in the admin guest: \(seen.output)", seen.output == "absent")
        }
        let write = await exec(engine, "managed-readonly", ["/bin/sh", "-c", "id -u; touch /etc/claude-code/planted 2>&1 && echo written || echo refused"])
        checks.record("3. /etc/claude-code can't be written, even as root: \(write.output)", write.output.hasSuffix("refused"))
        let settings = await exec(engine, "managed-settings", ["cat", "/etc/claude-code/managed-settings.json"])
        checks.record("3. the managed settings are Visor's: \(settings.output)",
                      settings.output.contains("\"disableAllHooks\": true") && settings.output.contains("\"allowManagedHooksOnly\": true"))
        let mounts = await exec(engine, "mounts", ["/bin/sh", "-c", "grep -E 'virtiofs|9p' /proc/mounts | cut -d' ' -f2"])
        Self.say("the admin guest's shares: \(mounts.output)")

        // 1. Claude's hooks, planted after the boot.
        let user = await hookRuns(engine, lease: ContainerEngine.adminName, claudeFolder: claudeFolder,
                                  project: area.appendingPathComponent("p1").path,
                                  marker: area.appendingPathComponent("user-marker").path, inUserSettings: true)
        let project = await hookRuns(engine, lease: ContainerEngine.adminName, claudeFolder: claudeFolder,
                                     project: area.appendingPathComponent("p2").path,
                                     marker: area.appendingPathComponent("project-marker").path, inUserSettings: false)
        for (where_, run) in [("~/.claude/settings.json", user), ("a project's .claude/settings.json", project)] {
            let why = !controlRan ? " (inconclusive: the control's claude didn't start or its hook didn't run)"
                : !run.claudeStarted ? " (inconclusive: claude didn't demonstrably start in the admin guest: \(run.said))" : ""
            checks.record("1. claude starts in the admin guest, and a SessionStart hook planted in \(where_) doesn't run" + why,
                          controlRan && run.claudeStarted && !run.ran)
        }
        let debug = await exec(engine, "claude-debug", ["/bin/sh", "-c",
            "cd \(area.path)/p1 && CLAUDE_CONFIG_DIR=\(claudeFolder) timeout 60 claude -p hi --debug > /tmp/claude-debug.txt 2>&1; "
                + "echo \"status=$?\"; grep -iE 'managed|policy|hook|/etc/claude-code' /tmp/claude-debug.txt | head -20; "
                + "grep -rilE 'managed-settings|/etc/claude-code' \(claudeFolder)/debug 2>/dev/null | head -3; "
                + "echo '--- its first lines:'; head -10 /tmp/claude-debug.txt; true"])
        Self.say("claude --debug in the admin guest (its status, its lines on managed settings and hooks, then its first lines): \(debug.output)")

        // 2. git.
        let repo = area.appendingPathComponent("clone").path
        let gitMarker = area.appendingPathComponent("git-marker").path
        let script = """
            set -e
            git init -q \(repo) && cd \(repo)
            git config core.hooksPath .githooks
            mkdir -p .githooks && printf '#!/bin/sh\\ntouch \(gitMarker)\\n' > .githooks/pre-commit && chmod +x .githooks/pre-commit
            printf '#!/bin/sh\\ntouch \(gitMarker)\\n' > .git/hooks/pre-commit && chmod +x .git/hooks/pre-commit
            echo "hooksPath=$(git config core.hooksPath)"
            echo "fsmonitor=$(git config core.fsmonitor)"
            git -c user.name=e2e -c user.email=e2e@example.invalid commit -q --allow-empty -m e2e
            test -e \(gitMarker) && echo hook-ran || echo hook-did-not-run
            """
        let git = await exec(engine, "git", ["/bin/sh", "-c", script], environment: VisorServer.adminGitEnvironment)
        checks.record("2. core.hooksPath is /dev/null over the repository's .githooks: \(git.output)", git.output.contains("hooksPath=/dev/null"))
        checks.record("2. core.fsmonitor is false", git.output.contains("fsmonitor=false"))
        checks.record("2. a planted pre-commit hook doesn't run on a commit", git.output.hasSuffix("hook-did-not-run"))

        _ = await engine.stop()
    }

    /// How a planted SessionStart hook went: whether it ran (its marker
    /// there after), whether claude demonstrably started (agent-proxy saw
    /// the container reach Anthropic meanwhile), and claude's exit status and
    /// first lines. The prompt goes nowhere (no Claude credential).
    struct HookRun {
        var ran: Bool
        var claudeStarted: Bool
        var said: String
    }

    func hookRuns(_ engine: ContainerEngine, lease: String, claudeFolder: String, project: String, marker: String,
                  inUserSettings: Bool) async -> HookRun {
        let settings = inUserSettings ? "\(claudeFolder)/settings.json" : "\(project)/.claude/settings.json"
        let hook = #"{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"touch MARKER"}]}]}}"#
            .replacingOccurrences(of: "MARKER", with: marker)
        let script = """
            mkdir -p \(project)/.claude \(claudeFolder)
            printf '%s' '\(hook)' > \(settings)
            cd \(project) && out=$(CLAUDE_CONFIG_DIR=\(claudeFolder) timeout 60 claude -p hi 2>&1); status=$?
            echo "status=$status"
            printf '%s\\n' "$out" | head -3 | sed 's/^/claude: /'
            test -e \(marker) && echo ran || echo did-not-run
            """
        let before = ClaudeReach.count(lease)
        let result = await exec(engine, "hook-\(inUserSettings ? "user" : "project")-\(UUID().uuidString.prefix(6))", ["/bin/sh", "-c", script])
        let reached = ClaudeReach.count(lease) - before
        let ran = result.output.hasSuffix("ran") && !result.output.hasSuffix("did-not-run")
        // Started: it reached Anthropic, and wasn't "not found" (127) or
        // "not executable" (126).
        let missing = result.output.contains("status=127") || result.output.contains("status=126")
        let started = reached > 0 && !missing
        let said = "\(result.output) | \(reached) request(s) to api.anthropic.com from \(lease) meanwhile"
        Self.say("claude with a hook planted in \(settings): \(said)")
        return HookRun(ran: ran, claudeStarted: started, said: said)
    }
}

/// What agent-proxy said of each container's requests to Anthropic, counted:
/// the proof that a claude in it started (a claude with no credential still
/// asks).
enum ClaudeReach {
    private static let counts = Mutex<[String: Int]>([:])

    /// A line of agent-proxy's log taken: `container:<lease> CONNECT
    /// api.anthropic.com` counted for its lease.
    static func heard(_ line: String) {
        guard line.contains("CONNECT api.anthropic.com"), let start = line.range(of: "container:") else { return }
        let lease = line[start.upperBound...].prefix { $0 != " " }
        counts.withLock { $0[String(lease), default: 0] += 1 }
    }

    static func count(_ lease: String) -> Int { counts.withLock { $0[lease] ?? 0 } }
}

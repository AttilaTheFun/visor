// `--admin`: the admin container's isolation, checked on a real guest
// booted from this build (docs/containers.md, "The admin area"; the approve
// route doesn't merge until these pass, the output pasted in its PR):
//
// 0. Control, in a Sessions container (no managed settings): `claude -p`
//    with a SessionStart hook planted in its Claude folder's settings.json
//    runs it (the hook's marker file appears). Without this, a hook's not
//    running in the admin guest would prove nothing.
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
            controlRan = await hookRuns(control, claudeFolder: claude.path, project: scratch.sessions.appendingPathComponent("control").path,
                                        marker: scratch.sessions.appendingPathComponent("control-marker").path, inUserSettings: true)
            checks.record("control: without managed settings, a SessionStart hook planted in its settings.json runs", controlRan)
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
        let userRan = await hookRuns(engine, claudeFolder: claudeFolder, project: area.appendingPathComponent("p1").path,
                                     marker: area.appendingPathComponent("user-marker").path, inUserSettings: true)
        let projectRan = await hookRuns(engine, claudeFolder: claudeFolder, project: area.appendingPathComponent("p2").path,
                                        marker: area.appendingPathComponent("project-marker").path, inUserSettings: false)
        let conclusive = controlRan ? "" : " (inconclusive: the control's hook didn't run either)"
        checks.record("1. a SessionStart hook planted in ~/.claude/settings.json doesn't run in the admin guest" + conclusive,
                      !userRan && controlRan)
        checks.record("1. a SessionStart hook planted in a project's .claude/settings.json doesn't run in the admin guest" + conclusive,
                      !projectRan && controlRan)
        let debug = await exec(engine, "claude-debug", ["/bin/sh", "-c",
            "cd \(area.path)/p1 && CLAUDE_CONFIG_DIR=\(claudeFolder) timeout 60 claude -p hi --debug 2>&1 | grep -iE 'managed|policy|hook' | head -20; true"])
        Self.say("claude --debug, its lines on managed settings and hooks: \(debug.output)")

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

    /// Whether a SessionStart hook planted in `claudeFolder`'s
    /// settings.json (`inUserSettings`) or in `project`'s
    /// .claude/settings.json runs when `claude -p` starts there: its marker
    /// file there after. The prompt goes nowhere (no Claude credential).
    private func hookRuns(_ engine: ContainerEngine, claudeFolder: String, project: String, marker: String, inUserSettings: Bool) async -> Bool {
        let settings = inUserSettings ? "\(claudeFolder)/settings.json" : "\(project)/.claude/settings.json"
        let hook = #"{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"touch MARKER"}]}]}}"#
            .replacingOccurrences(of: "MARKER", with: marker)
        let script = """
            mkdir -p \(project)/.claude \(claudeFolder)
            printf '%s' '\(hook)' > \(settings)
            cd \(project) && CLAUDE_CONFIG_DIR=\(claudeFolder) timeout 60 claude -p hi > /dev/null 2>&1
            test -e \(marker) && echo ran || echo did-not-run
            """
        let result = await exec(engine, "hook-\(inUserSettings ? "user" : "project")-\(UUID().uuidString.prefix(6))", ["/bin/sh", "-c", script])
        Self.say("claude with a hook planted in \(settings): \(result.output)")
        return result.output.hasSuffix("ran") && !result.output.hasSuffix("did-not-run")
    }
}

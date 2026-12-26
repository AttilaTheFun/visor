// mac_app, an admin session's look at the computer's own apps
// (docs/containers.md, "The computer's apps"): those the owner named in
// admin-apps.json, shown, or reopened (asked to quit if it runs, never
// forced, then opened). Nothing is installed, and no path or command is
// taken from an agent. Only for an agent this server started in the admin
// container for a session placed there now (adminMover). Each reopening,
// and each refusal of one, is in the admin trail; a look isn't.

import Foundation
import VisorProtocol

extension VisorServer {
    /// The names an agent `agent` of `session` may give mac_app: none
    /// (so no tool) but for an admin session's, where the owner named any.
    package func adminAppNames(session: String, agent: String) -> [AdminAppName] {
        guard computerApps != nil, adminMover(session: session, agent: agent) != nil else { return [] }
        do {
            return try AdminApp.load(AdminApp.file(in: VisorServer.settingsURL.deletingLastPathComponent())).map { AdminAppName($0.name, reopen: $0.reopen) }
        } catch {
            Self.log("admin: \(error)")
            return []
        }
    }

    /// mac_app, asked by the agent `agent` of `session` (both the driver's
    /// word, from its token).
    package func answerAdminApp(fields: [String: JSONValue], session: String, agent: String?) async -> (ok: Bool, text: String) {
        guard let agent, let asker = adminMover(session: session, agent: agent) else {
            Self.log("admin: mac_app asked by \(session)'s agent, which isn't in the admin container: refused")
            return (false, "Only an agent in Visor's admin container can use mac_app, and this session isn't there.")
        }
        guard let computerApps else { return (false, "This Visor can't look at the computer's apps.") }
        let apps: [AdminApp]
        do {
            apps = try AdminApp.load(AdminApp.file(in: VisorServer.settingsURL.deletingLastPathComponent()))
        } catch {
            return (false, "\(error).")
        }
        guard !apps.isEmpty else { return (false, "The computer's owner has named no apps for mac_app (admin-apps.json).") }
        guard let app = apps.first(where: { $0.name == fields["app"]?.string }) else {
            return (false, "`app` is one of: \(apps.map(\.name).joined(separator: ", ")).")
        }
        switch fields["action"]?.string {
        case "show": return (true, await shown(app, computerApps))
        case "reopen":
            let answer = await reopen(app, computerApps)
            adminPlacements.record(AdminAuditEntry(at: Date().timeIntervalSince1970, event: .macApp,
                                                   request: adminPlacements.active(for: session)?.id ?? "", session: session,
                                                   title: asker.info.title, by: Self.adminMoverLabel(asker),
                                                   detail: (answer.ok ? "" : "not done: ") + answer.text))
            Self.log("admin: mac_app reopen \(app.name), by \(asker.info.title) (\(session)): \(answer.text)")
            return answer
        default: return (false, "`action` is show or reopen.")
        }
    }

    /// `app` as it is now, a fact a line.
    private func shown(_ app: AdminApp, _ computer: any ComputerApps) async -> String {
        async let state = computer.state(of: app.bundle, agent: app.agent)
        async let published = Self.published(app, computer)
        async let answers = Self.answers(app)
        let now = await state
        var lines: [String] = []
        if now.running {
            lines.append("App: running" + (now.since.map { ", since \($0.formatted(.iso8601))" } ?? ""))
        } else {
            lines.append("App: " + (now.version == nil ? "not installed" : "not running"))
        }
        if app.agent != nil {
            lines.append("Background agent: " + (now.agentRunning.map { $0 ? "running" : "not running" } ?? "not known"))
        }
        lines.append("Installed version: " + (now.version ?? "none"))
        if let published = await published { lines.append("Newest published version: " + published) }
        if let answers = await answers { lines.append("Answers: " + answers) }
        if now.running, now.agentRunning == false { lines.append("Its background agent is down while the app runs.") }
        return "\(app.name) on \(hostName)\n" + lines.joined(separator: "\n")
    }

    private nonisolated static func published(_ app: AdminApp, _ computer: any ComputerApps) async -> String? {
        guard let repository = app.repository else { return nil }
        do {
            return try await computer.published(repository)
        } catch {
            return "not known (\(error))"
        }
    }

    private nonisolated static func answers(_ app: AdminApp) async -> String? {
        guard let health = app.health else { return nil }
        do {
            let answer = try await ServerPlatform.current.fetching.fetch(OutgoingRequest(url: health, timeout: 10))
            return answer.status == 200 ? "yes" : "no (status \(answer.status))"
        } catch {
            return "no (it can't be reached, or didn't answer in 10 s)"
        }
    }

    private func reopen(_ app: AdminApp, _ computer: any ComputerApps) async -> (ok: Bool, text: String) {
        guard app.reopen != .never else {
            return (false, "\(app.name) may only be shown: the computer's owner hasn't allowed reopening it (admin-apps.json).")
        }
        guard reopeningApps.insert(app.name).inserted else { return (false, "\(app.name) is being reopened already.") }
        defer { reopeningApps.remove(app.name) }
        let before = await computer.state(of: app.bundle, agent: app.agent)
        guard let version = before.version else { return (false, "\(app.name) isn't installed on this computer.") }
        if app.reopen == .ifNotRunning {
            // Any process of the app's counts, its background agent too, and
            // both are asked again right before the app is opened. The system
            // doesn't list a plain program as an app, so launchd is asked of
            // the agent; one it can't say of counts as running.
            var running = before.running
            if !running { running = await computer.state(of: app.bundle, agent: nil).running }
            let agentRunning = app.agent == nil ? false : await computer.state(of: app.bundle, agent: app.agent).agentRunning
            guard !running, agentRunning == false else {
                let what = running ? "is running" : (agentRunning == true ? "has" : "may have") + " its background agent running"
                return (false, "\(app.name) \(what), and the computer's owner lets it be opened only while it isn't running: it is left as it is.")
            }
        } else if before.running {
            guard await computer.quit(app.bundle, agent: app.agent) else {
                return (false, "\(app.name) couldn't be asked to quit: it is left as it is.")
            }
            guard await settled(app, computer, running: false, within: Self.appQuitWait) else {
                return (false, "\(app.name) was asked to quit and still runs after \(Int(Self.appQuitWait)) s: it is left as it is. "
                    + "It may be asking something on the computer's screen.")
            }
        }
        if let why = await computer.open(app.bundle) {
            return (false, "\(app.name)" + (before.running ? " quit, but" : "") + " couldn't be opened: \(why)")
        }
        guard await settled(app, computer, running: true, within: Self.appOpenWait) else {
            return (false, "\(app.name) was opened, but isn't running after \(Int(Self.appOpenWait)) s.")
        }
        return (true, "\(app.name) \(version) " + (before.running ? "quit and was opened again." : "wasn't running, and was opened."))
    }

    /// Whether `app` came to be `running` (or not) within `seconds`.
    private func settled(_ app: AdminApp, _ computer: any ComputerApps, running: Bool, within seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            if await computer.state(of: app.bundle, agent: app.agent).running == running { return true }
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: Self.appLook)
        }
    }
}

// The Sessions container, as the server serves it (docs/containers.md):
// `GET /api/container`, its state, resources, image and errors, and
// `POST /api/container/start`, `/stop` and `/restart`, each an admin's (as every REST
// route is), each saying too whether it's signed in to Claude; and turning
// it on giving agent-proxy a relay port, its way out, where none is set. Without an engine (Linux, the
// app's own server, a test), it's off, and says why. The admin container's
// the same at `/api/container/admin`, `…/admin/start`, `/stop` and
// `/restart`: its own VM and relay token, on the same relay port. And
// `POST /api/container/antigravity/install`, `/uninstall` and `/forget`
// (VisorServer+ContainerAntigravity), and `/api/container/programs…`
// (VisorServer+ContainerPrograms), and `…/restart-idle` and `/cancel-restart`
// (VisorServer+IdleRestart).

import Foundation
import VisorProtocol

extension VisorServer {
    /// What a server without the engine says of it.
    static let noContainerEngine = "The Sessions container runs in Visor's background server on a Mac with macOS 26 or later; "
        + "this server has none."

    /// What a server without the admin container's engine says of it.
    static let noAdminContainerEngine = "The admin container runs in Visor's background server on a Mac with macOS 26 or later; "
        + "this server has none."

    /// `/api/container…`, answered once the engine has; `/api/container/admin…`
    /// the admin container's, as the Sessions container's.
    func routeContainer(_ request: HTTPRequest, parts: [String], respond: @escaping (HTTPResponse) -> Void) {
        if parts.count >= 2, parts[1] == "programs" { return routeContainerPrograms(request, parts: parts, respond: respond) }
        if parts.count >= 2, parts[1] == "read-only-disks" { return routeContainerReadOnlyDisks(request, parts: parts, respond: respond) }
        if request.method == "POST", parts.count == 3, parts[1] == "antigravity", let action = AntigravityAction(rawValue: parts[2]) {
            Task {
                if let refusal = await antigravityAct(action) { return respond(HTTPResponse(409, Envelope.error(refusal.reason).encoded())) }
                respond(.json(await containerStatus { await $0.status() }.json.encoded()))
            }
            return
        }
        let admin = parts.count >= 2 && parts[1] == "admin"
        let rest = admin ? [parts[0]] + parts.dropFirst(2) : parts
        let action = rest.count == 2 ? rest[1] : nil
        switch (request.method, rest.count, action) {
        case ("GET", 1, nil), ("POST", 2, "start"), ("POST", 2, "stop"), ("POST", 2, "restart"),
             ("POST", 2, "restart-idle"), ("POST", 2, "cancel-restart"), ("POST", 2, "new-disk"): break
        default: return respond(HTTPResponse(404, "{\"error\":\"not found\"}"))
        }
        // New Disk says plainly what it wants ({"wanted": true|false}), so a
        // request sent twice, or by a second client, can't flip it: a missing
        // or wrong value is refused, and the same value twice changes nothing.
        var newDiskWanted = false
        if action == "new-disk" {
            guard let wanted = parseJSON(request.body)?["wanted"].bool else {
                return respond(HTTPResponse(400, Envelope.error("{\"wanted\": true} or {\"wanted\": false} is required").encoded()))
            }
            newDiskWanted = wanted
        }
        let placed: PlacedContainer = admin ? .admin : .sessions
        Task {
            if action == "restart-idle" { restartWhenIdle(placed) }
            // Stopped by hand: nothing left to wait for.
            if action == "cancel-restart" || action == "stop" { cancelIdleRestart(placed) }
            let act: (any SessionsContainer) async -> ContainerStatus = switch action {
            case "start": { await $0.start() }
            case "stop": { await $0.stop() }
            case "restart": { engine in await self.restartNow(placed) { await engine.restart() } }
            case "new-disk": { await $0.newDisk(wanted: newDiskWanted) }
            default: { await $0.status() }
            }
            let status = admin ? await adminContainerStatus(act) : await containerStatus(act)
            // Started (or restarted): the sessions whose agents ended with it
            // carry on.
            if action == "start" || action == "restart", status.takesSessions {
                resumeHeldContainerSessions(in: placed)
            }
            respond(.json(status.json.encoded()))
        }
    }

    /// The admin container as `act` leaves it, and, while it runs,
    /// whether it's signed in to Claude; off, saying why, without an engine.
    func adminContainerStatus(_ act: (any SessionsContainer) async -> ContainerStatus) async -> ContainerStatus {
        var status: ContainerStatus
        if let engine = adminContainer {
            status = await act(engine)
        } else {
            status = ContainerStatus(state: .off, enabled: settings.adminContainer?.enabled ?? false,
                                     relayPort: settings.agentProxy?.relayPort, errors: [Self.noAdminContainerEngine])
        }
        if status.state == .running, adminContainer != nil {
            status.claudeSignedIn = await checkContainerClaudeSignIn(in: .admin, running: true).map { $0 && containerSignedInByItself(.admin) }
        }
        status.idleRestart = idleRestartStatus(.admin)
        return status
    }

    /// How the container stands, as `act` leaves it, and, while it runs,
    /// whether it's signed in to Claude (VisorServer+ContainerSignedIn); off, saying why,
    /// without an engine.
    func containerStatus(_ act: (any SessionsContainer) async -> ContainerStatus) async -> ContainerStatus {
        var status: ContainerStatus
        if let engine = sessionsContainer {
            status = await act(engine)
        } else {
            status = ContainerStatus(state: .off, enabled: settings.container?.enabled ?? false, relayPort: settings.agentProxy?.relayPort,
                                     errors: [Self.noContainerEngine])
        }
        if status.state == .running, sessionsContainer != nil {
            status.claudeSignedIn = await checkContainerClaudeSignIn(running: true).map { $0 && containerSignedInByItself() }
        }
        status.agents = containerAgentsNow.map(\.rawValue)
        status.moves = Self.containerAgents.map(\.rawValue)
        status.routes = await offeredContainerRoutes(status)
        if let codexSignIn {
            status.codexSignedIn = codexSignIn.signedIn
            status.codexSignInProblem = codexSignIn.problem
        }
        status.antigravity = antigravityStatus(status)
        status.idleRestart = idleRestartStatus(.sessions)
        status.readOnlyDiskWork = readOnlyDiskJob?.work
        return status
    }

    /// The engines told of the settings, after agent-proxy is given a relay
    /// port if a container is on and it has none: one port for both, each
    /// stream's header naming its container.
    func containerSettingsChanged() {
        let engines = [sessionsContainer, adminContainer].compactMap { $0 }
        guard let engine = engines.first else { return }
        let on = settings.container?.enabled == true && sessionsContainer != nil
            || settings.adminContainer?.enabled == true && adminContainer != nil
        if on, settings.agentProxy?.relayPort == nil {
            let mcp = settings.agentProxy?.mcp?.port
            if let port = RelayPortChoice.choose(alsoAvoided: mcp.map { [$0] } ?? [], isFree: { engine.loopbackPortIsFree($0) }) {
                var proxy = settings.agentProxy ?? AgentProxySettings()
                proxy.relayPort = port
                Self.log("a container is on: agent-proxy's relay port is \(port), its way out")
                settings.agentProxy = proxy
                settings.keep(at: Self.settingsURL)
                for engine in engines { engine.settingsChanged(settings) }
                return
            }
            Self.log("a container is on, but no loopback port is free for agent-proxy's relay: it has no egress")
        }
        for engine in engines { engine.settingsChanged(settings) }
    }
}

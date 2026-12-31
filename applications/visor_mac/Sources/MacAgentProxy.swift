// Visor's agent-proxy on the Mac (docs/agent-proxy.md): this app's own
// executable, so it reads the server's keychain items (MacPlaces'
// server service) as the app does.
//
// - `Visor --agent-proxy`: the proxy itself, the launchd job the server in
//   the app kept until 0.72.1 (AgentProxyJob), never the app's UI; its job
//   is removed as the server folds the proxy in.
// - `Visor agent-proxy secret-set <name>` (and `secret-remove`): one of its
//   secrets kept, piped in on standard input.
// - In the server, in the app's process (from 0.72.1, MacServer.run) or the
//   server agent's (`Visor --server`, until then): folded in, as on Linux.
//   The job is stopped and removed first, then the proxy started inside the
//   server when `agentProxy` is set, and started again when it changes
//   (`refold`: the Sessions container turned on gives it a relay port). Here,
//   beside the Sessions container, its MCP pass-through takes each container
//   agent's own token too, the server saying whose it is; and the server
//   asks it who those agents commit as (the GitHub App's bot).

import Foundation
import VisorAgentProxy
import VisorAgentProxyHost
import VisorServer
import VisorServerApple
import VisorServerPOSIX
import VisorServerCLI

@MainActor
enum MacAgentProxy {
    /// The server's data folder (MacPlaces': on the Visor volume once it's
    /// there) and the egress log beside Visor's other logs.
    static var places: AgentProxyHost.Places {
        AgentProxyHost.Places(dataDirectory: MacPlaces.data, egressLog: AgentProxyJob.egressLogPath(logs: MacPlaces.folders.logs.path))
    }

    /// Runs the proxy or its command when `arguments` ask for one, and
    /// ends the process; returns otherwise, for the app to start.
    static func handle(_ arguments: [String]) {
        let given = Array(arguments.dropFirst())
        let secrets = KeychainSecrets(service: MacPlaces.serverService)
        if given.first == AgentProxyJob.argument {
            // Where Visor's things are; nothing moved here (the server's to do).
            MacPlaces.settle(runsServer: false, client: false, log: { NSLog("Visor agent-proxy: %@", $0) })
            AgentProxyHost.run(AgentProxyHost.Launch(places: places, secrets: secrets, version: VisorMacApp.bundleVersion,
                                                     logFile: AgentProxyJob.logPath(logs: MacPlaces.folders.logs.path)))
        }
        if given.first == "agent-proxy", let verb = given.dropFirst().first, EntryCommand.verbs.contains(verb) {
            // The entries, asked of the server running in Visor.app over its
            // socket file, with the admin token the keychain keeps (as `Visor
            // admin-token` reads it), so a change is live in its proxy
            // (EntryCommand). Nothing secret is printed.
            MacServer.prepare(runsServer: false, client: false)
            let token = ServerPlatform.current.secrets.get(VisorServer.adminTokenSecret)
            let rest = Array(given.dropFirst())
            Task { @MainActor in
                let status = await EntryCommand.main(rest) { method, path, body in
                    do {
                        return try await LocalServerCall(method: method, path: path, bearer: token, body: body)
                            .send(connect: { await POSIXUnixSocket.connect($0) })
                    } catch let error as CommandLineError {
                        switch error {
                        case .failed(let why), .usage(let why): throw EntryCommand.Refusal(why)
                        }
                    }
                }
                exit(status)
            }
            dispatchMain()
        }
        if given.first == "agent-proxy" {
            // The admin container's secrets (`admin/…`) go to the data-protection
            // keychain alone, as the server keeps them (MacSecrets): refused where
            // this build has none, never put in the login keychain.
            let rest = Array(given.dropFirst())
            if rest.count == 2, let name = AgentProxySettings.importableName(rest[1]),
               AgentProxySettings.isAdminSecret(AgentProxySettings.secretKey(name)) {
                let (protected, why) = KeychainSecrets.dataProtection(service: MacPlaces.serverService, bundleID: MacPlaces.own)
                guard let protected else {
                    FileHandle.standardError.write(Data("agent-proxy: \(rest[1]) is kept in the data-protection keychain alone, and \(why)\n".utf8))
                    exit(1)
                }
                exit(AgentProxyCommand.main(rest, secrets: protected))
            }
            exit(AgentProxyCommand.main(rest, secrets: secrets))
        }
    }

    /// What runs inside the server, held for its life, and the
    /// settings it was started with (AgentProxyHost.digest); nil until
    /// it's folded in.
    private static var folded: AgentProxyHost.Running?
    private static var foldedDigest: String?
    /// Whose a container agent's token is, as the server in this process
    /// says (VisorServer.passThroughSession), once it's folded in; and
    /// whether a token may be one at all, said at once from the server's
    /// keys (VisorServer.passThroughTokenCheck) before that is waited on.
    private static var agentSession: (@Sendable (String) async -> String?)?
    private static var agentTokenCheck: (@Sendable (String) -> Bool)?
    /// The owner's GitHub for the admin container's streams (OwnerGitHub),
    /// each write it makes kept in the server's admin trail.
    private static var adminGitHub: AdminGitHub?
    /// The admin container's Nimbus calls (AdminMCP): whether a token is an
    /// admin container agent's, and each call kept in the server's trail.
    private static var adminMCP: AdminMCPCallers?

    /// The admin calls' callers for `server`.
    static func adminMCP(for server: VisorServer) -> AdminMCPCallers {
        AdminMCPCallers(isAdmin: { token in await server.passThroughIsAdmin(for: token) }, called: { call in
            let session = call.session, summary = call.summary, withKey = call.withAdminKey
            Task { @MainActor in
                if withKey { server.adminNimbusCalled(session: session, summary: summary) } else { server.adminToolCalled(session: session, summary: summary) }
            }
        })
    }

    /// The owner's GitHub, its writes said to `server`'s admin trail.
    static func adminGitHub(for server: VisorServer) -> AdminGitHub {
        AdminGitHub(credential: { try await OwnerGitHub.credential() }, wrote: { write in
            let summary = write.summary, repository = write.repository
            Task { @MainActor in server.adminGitHubWrote(summary, repository: repository) }
        }, answered: { credential, status in OwnerGitHub.personal.answered(credential, status: status) })
    }

    /// The owner told, on every device, before the personal GitHub token
    /// ends (PersonalGitHubToken.warnings): looked at each hour.
    private static func warnOfPersonalToken(_ server: VisorServer) {
        Task { [weak server] in
            while let server {
                if let warning = OwnerGitHub.personal.warning() { server.tellOwner(warning) }
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    /// In the server: the job gone (its ports are the proxy's here),
    /// then the proxy started in this process, with the server's secrets,
    /// when `agentProxy` is set. A change takes a restart, as on Linux.
    static func foldIn(_ server: VisorServer) async {
        let log: @Sendable (String) -> Void = { ServerPlatform.current.log("agent-proxy: \($0)") }
        log("folding into the server: its own launchd job settled first")
        await AgentProxyJob.settle(bundleID: MacPlaces.own, version: VisorMacApp.bundleVersion, places: places, folded: true,
                                   logs: MacPlaces.folders.logs.path, log: { ServerPlatform.current.log($0) })
        foldedDigest = AgentProxyHost.digest(server.settings.agentProxy)
        let session: @Sendable (String) async -> String? = { token in await server.passThroughSession(for: token) }
        agentSession = session
        let check = server.passThroughTokenCheck
        agentTokenCheck = check
        let admin = adminGitHub(for: server)
        adminGitHub = admin
        let adminCalls = adminMCP(for: server)
        adminMCP = adminCalls
        if let settings = server.settings.agentProxy {
            // Off the main actor: it reads the login keychain and binds its
            // ports, and a stall there (a keychain dialog waiting behind
            // the window) froze the whole app with nothing logged (the
            // Mini's 0.76.2 update). The container's boot still waits for
            // it, as its relay is the container's egress; a watchdog says
            // so while it does.
            let places = places, secrets = ServerPlatform.current.secrets, version = VisorMacApp.bundleVersion
            log("starting inside the server")
            let watchdog = Task {
                for waited in stride(from: 30, through: 600, by: 30) {
                    try? await Task.sleep(for: .seconds(30))
                    if Task.isCancelled { return }
                    log("still starting after \(waited) s; the Sessions container's boot waits for it (a keychain dialog on the screen?)")
                }
            }
            folded = await Task.detached {
                AgentProxyHost.start(settings, places: places, secrets: secrets, version: version, agentSession: session,
                                     agentTokenCheck: check, admin: admin, adminMCP: adminCalls,
                                     openRouter: OwnerOpenRouter.store.credential, log: log)
            }.value
            watchdog.cancel()
        } else {
            log("no agentProxy in settings.json: nothing runs inside the server")
        }
        // Asked of what's folded in when it's asked: started again, the new
        // one. Given once it's there (or isn't to be), for the container
        // agents carried on at the server's start, which wait for it
        // (MacServer.run: expected).
        // The admin container's agents commit as the owner (OwnerGitHub);
        // the Sessions container's as the gate's bot.
        server.ownerGitHub = { await OwnerGitHub.standing() }
        server.computerApps = MacComputerApps()
        warnOfPersonalToken(server)
        server.containerGitIdentity = { container in
            container == .admin ? await OwnerGitHub.gitIdentity() : await MacAgentProxy.gitIdentity()
        }
    }

    /// In the server, once folded in: started again with `settings`
    /// when they aren't what it runs with (the Sessions container turned
    /// on, giving it a relay port: docs/containers.md). Else nothing.
    static func refold(_ settings: AgentProxySettings?) {
        guard let digest = foldedDigest, digest != AgentProxyHost.digest(settings) else { return }
        foldedDigest = AgentProxyHost.digest(settings)
        folded?.stop()
        folded = nil
        guard let settings else { return }
        ServerPlatform.current.log("agent-proxy: its settings changed: started again")
        folded = AgentProxyHost.start(settings, places: places, secrets: ServerPlatform.current.secrets, version: VisorMacApp.bundleVersion,
                                      agentSession: agentSession, agentTokenCheck: agentTokenCheck, admin: adminGitHub, adminMCP: adminMCP,
                                      openRouter: OwnerOpenRouter.store.credential,
                                      log: { ServerPlatform.current.log("agent-proxy: \($0)") })
    }

    /// Who the container's agents commit as, from the proxy folded in now
    /// (none: no identity).
    static func gitIdentity() async -> ContainerGitIdentity? {
        await folded?.gitIdentity()
    }
}

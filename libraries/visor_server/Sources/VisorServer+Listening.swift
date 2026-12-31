// Listening: one port for the socket and the REST side, on loopback or
// on every interface, plain or over TLS, as the settings say; the same
// on a socket file only this user can open, for clients that come
// through the computer's own SSH (trusted: no password); and the agents'
// model lists kept fresh.

import ClaudeTranscript
import Foundation
import MessageCache
import VisorAgent
import VisorProtocol
import VisorSystem

extension VisorServer {
    /// Listens once there is a password (or nothing is asked); without
    /// one the menu says so and Settings is where to go. Visor.app's own
    /// server (`appKey` set) listens on its socket file from the start, so
    /// the app can set one.
    public func start() {
        if appKey != nil, socketListener == nil {
            _ = serving()
            listenForSSH()
        }
        // A password kept but unreadable for now (a locked keychain) is
        // no reason not to serve the port: every sign-in is refused until
        // it reads (VisorServer+PasswordUnreadable), and it's read again.
        guard listener == nil, !password.isEmpty || settings.asksNothing || passwordUnreadable != nil else { return }
        // An agent that has gone leaves a pipe that cannot be written to:
        // that is an error to the write, not a signal that ends the app.
        ServerPlatform.current.processes.ignoreBrokenPipes()
        // A native endpoint its pass-through would refuse, said once.
        logPassThroughTokenProblems()
        // Where the agents' tools are, for those not in the usual places.
        let tools = harnesses.all.map(\.tool) + AgentRoute.known.map(\.rawValue) + ["node"]
        Task {
            await ToolPath.locate(tools)
            broadcastCatalogs()
        }
        let http = serving()
        let options = ListeningOptions(port: port, everywhere: settings.reachableFromNetwork, tls: tlsIdentity)
        do {
            try listen(options)
        } catch {
            listening = false
            couldNotListen = true
            lastError = "\(error)"
            Self.log("could not listen on \(port): \(error); trying again for \(Self.listenRetries / 2) seconds")
            retryListening(options, for: http)
        }
        listenForSSH()
        // Said once listening is settled (a listen clears `lastError`).
        if passwordUnreadable != nil { watchUnreadablePassword() }
        keepModelsFresh()
        keepRemindingApprovals()
        keepCodexSignedIn()
        keepAgentsOnContainerAccount()
        keepWaking()
        tidyMailFiles()
        resumePending()
        // A super compact the last server went away under carries on.
        resumeSuperCompaction()
    }

    /// The socket file: `~/.visor/server.sock`, short enough for a socket
    /// path anywhere, in a folder of this user's alone; where the binary
    /// places it (`placedSocketPath`: Visor.app's on the Visor volume,
    /// `/Volumes/Visor/run/server.sock`); in VISOR_RUNTIME_DIR when that is
    /// set (a home that can't hold a socket) — or where a test or a staging
    /// server puts its own, away from the installed server's.
    public static var socketPath: String {
        if let socketPathOverride { return socketPathOverride }
        if let runtime = runtimeDirectory() { return runtime.appendingPathComponent("server.sock", isDirectory: false).path }
        if let placedSocketPath { return placedSocketPath }
        return legacySocketPath
    }
    public static var socketPathOverride: String?
    /// Where the binary keeps the socket file instead of `~/.visor`: set
    /// before the server starts, and in the clients of the same process.
    public static var placedSocketPath: String?

    /// `~/.visor/server.sock`: the socket file before the Visor volume, and
    /// what an SSH client of 0.64 still reaches (`nc -U
    /// ~/.visor/server.sock`). With the socket file placed elsewhere, it's a
    /// link to it for one release (0.65, and 0.66 for the app group's
    /// container), then goes (docs/DEVELOPMENT.md).
    public static var legacySocketPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".visor/server.sock", isDirectory: false).path
    }

    /// Where else the socket file was, linked to the one placed (with
    /// `legacySocketPath`) for a release: in 0.66, with the socket file in
    /// the app group's container, the Visor volume's `run/server.sock`,
    /// which a 0.65 SSH client asks for first.
    public static var legacySocketLinks: [String] = []

    /// The REST side's server, made the first time a listener needs it
    /// after a start (the socket file's may be first).
    private func serving() -> HTTPServer {
        if let http { return http }
        let http = HTTPServer { [weak self] request, respond in
            guard let self else { return respond(HTTPResponse(500, "{\"error\":\"gone\"}")) }
            self.route(request, respond: respond)
        }
        self.http = http
        return http
    }

    /// Listens on the socket file, when SSH clients are let in without a
    /// password, or Visor.app is this server's client (`appKey`). A system
    /// without socket files, or a folder that cannot be made, is logged and
    /// leaves the port as the only path.
    private func listenForSSH() {
        guard settings.sshEnabled || appKey != nil, socketListener == nil else { return }
        let path = Self.socketPath
        let folder = (path as NSString).deletingLastPathComponent
        // Another server answers there (the installed one, with this one a
        // headless or a test server beside it): its SSH clients stay its.
        if ServerPlatform.current.listening.answers(unixPath: path) {
            Self.log("not listening for SSH clients: another server answers at \(path); this one keeps to its port")
            return
        }
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            socketListener = try ServerPlatform.current.listening.listen(ListeningOptions(port: port, unixPath: path)) { [weak self] stream in
                self?.accept(stream, trusted: true)
            }
            Self.log("listening for SSH clients at \(path)")
            removeLegacySocketLinks(besides: path)
        } catch {
            Self.log("not listening for SSH clients: \(error)")
        }
    }

    /// The links to the socket file that 0.65 and 0.66 made for a release
    /// (`~/.visor/server.sock`, and `legacySocketLinks`), removed: a link
    /// alone, never a socket another server answers at, and `~/.visor` with
    /// it once it's empty. Visor keeps nothing in the home folder
    /// (docs/sandboxed.md).
    private func removeLegacySocketLinks(besides path: String) {
        guard Self.socketPathOverride == nil else { return }
        Self.removeSocketLinks([Self.legacySocketPath] + Self.legacySocketLinks, besides: path)
    }

    /// Each of `links` that is a symbolic link, and isn't `path`, removed;
    /// its folder too once it's empty, unless `path` is in it. What was
    /// removed.
    @discardableResult
    static func removeSocketLinks(_ links: [String], besides path: String) -> [String] {
        let files = FileManager.default
        var removed: [String] = []
        for link in links where link != path {
            guard (try? files.destinationOfSymbolicLink(atPath: link)) != nil else { continue }
            do {
                try files.removeItem(atPath: link)
                removed.append(link)
                log("removed \(link), a link to the socket file from 0.65")
            } catch {
                log("\(link) couldn't be removed: \(error)")
            }
            let folder = (link as NSString).deletingLastPathComponent
            if !path.hasPrefix(folder + "/"), (try? files.contentsOfDirectory(atPath: folder))?.isEmpty == true {
                try? files.removeItem(atPath: folder)
            }
        }
        return removed
    }

    /// Asks the agents for their models now and every few hours (a new
    /// model, a changed plan), and tells the clients when a list changed.
    /// Again a few minutes after the first answer, and after one that
    /// dropped models: one given while the account was still being checked
    /// can be the base models alone. An agent that didn't answer (the
    /// Sessions container still starting) is asked again in seconds, then
    /// less and less often (modelsWait), and once the container takes
    /// sessions (askModelsAgain).
    func keepModelsFresh() {
        modelsRefresh?.cancel()
        modelsRefresh = Task {
            var first = true
            var unanswered = 0
            while !Task.isCancelled {
                modelsBeingAsked = true
                modelsWantedAgain = false
                // In the Sessions container while it's on (VisorServer+ContainerClaude).
                async let claude = refreshClaudeModels()
                async let codex = askCodexModels()
                async let routes = RouteModels.refresh { [weak self] in await self?.openRouterList()?.every }
                async let contained: Void = refreshContainerRoutes()
                let answers = await (claude, codex, routes)
                await contained
                if answers.0 == .changed || answers.1 == .changed { KeptModels.save(to: Self.modelsURL) }
                if answers.0 == .changed || answers.1 == .changed || answers.2 == .changed { broadcastCatalogs() }
                guard !Task.isCancelled else { return }
                modelsBeingAsked = false
                modelsUnanswered = answers.0 == .unanswered || answers.1 == .unanswered
                unanswered = modelsUnanswered ? unanswered + 1 : 0
                let again = Self.modelsWait(unanswered: unanswered, soon: first || answers.0 == .doubted)
                if !modelsUnanswered { first = false }
                if modelsUnanswered, modelsWantedAgain { continue }
                try? await Task.sleep(for: again)
            }
        }
    }

    /// How long until the agents are asked for their models again: after
    /// `unanswered` asks in a row without an answer, ten seconds at first
    /// and half an hour at most; else a few minutes when `soon`, or hours.
    static func modelsWait(unanswered: Int, soon: Bool) -> Duration {
        let waits = [10, 20, 30, 60, 120, 300]
        if unanswered > 0 { return .seconds(unanswered <= waits.count ? waits[unanswered - 1] : 30 * 60) }
        return .seconds(soon ? 5 * 60 : 6 * 60 * 60)
    }

    /// The Sessions container takes sessions now: an agent that didn't
    /// answer for its models is asked again at once, or right after the ask
    /// under way, which may have begun before the container could answer.
    func askModelsAgain() {
        if modelsBeingAsked { modelsWantedAgain = true }
        guard modelsUnanswered else { return }
        modelsUnanswered = false
        keepModelsFresh()
    }

    /// How many times, half a second apart, a port that couldn't be
    /// listened on is tried again: the server this one replaces may still
    /// be letting go of it (a restart, 2 Nov 2026).
    static let listenRetries = 20

    /// Listens on the port, as the options say.
    private func listen(_ options: ListeningOptions) throws {
        listener = try ServerPlatform.current.listening.listen(options) { [weak self] stream in self?.accept(stream) }
        listening = true
        couldNotListen = false
        // The unreadable password's notice stays until it reads.
        if passwordUnreadable == nil { lastError = nil }
        Self.log("listening on \(options.everywhere ? "every interface" : "127.0.0.1"):\(port)\(options.tls == nil ? "" : " with TLS")")
    }

    /// The port tried again, half a second apart, while this start's
    /// listening stands (not stopped, nor started again since).
    private func retryListening(_ options: ListeningOptions, for http: HTTPServer) {
        Task {
            for _ in 0..<Self.listenRetries {
                try? await Task.sleep(for: .milliseconds(500))
                guard self.http === http, listener == nil else { return }
                do {
                    try listen(options)
                    return
                } catch {
                    lastError = "\(error)"
                }
            }
            Self.log("could not listen on \(port): \(lastError ?? "")")
        }
    }

    public func stop() {
        stopListening()
        // Whoever was waiting on a transcript gets what there is, now.
        for record in sessions { answerTranscriptWaiters(for: record) }
        for connection in connections.values { connection.close() }
        connections.removeAll()
        clientCount = 0
    }

    func stopListening() {
        listener?.stop()
        listener = nil
        socketListener?.stop()
        socketListener = nil
        listening = false
        couldNotListen = false
        http = nil
    }

    /// A connection: its first bytes say whether it is the live channel or
    /// a request of the REST side. A trusted one (the socket file) is let
    /// in without the password.
    func accept(_ stream: any ByteStream, trusted: Bool = false) {
        // A path that is off: the connection is closed unanswered.
        if !trusted, !admits(localAddress: stream.localAddress) {
            if let address = stream.localAddress, refusedPaths.insert(address).inserted {
                Self.log("a connection on \(address) was refused: that network path is off")
            }
            stream.close()
            return
        }
        FrontDoor(stream: stream, socket: { [weak self] stream, received in
            self?.acceptClient(stream, received: received, trusted: trusted)
        }, http: { [weak self] stream, received in
            self?.http?.serve(stream, received: received, trusted: trusted)
        }).start()
    }

    private func acceptClient(_ stream: any ByteStream, received: Data, trusted: Bool) {
        let client = ClientConnection(stream: stream, received: received)
        if let end = HTTPServer.headerEnd(received) {
            client.headers = HTTPServer.headers(String(decoding: received[..<end], as: UTF8.self))
        }
        // Another site's page: its upgrade refused (BrowserOrigin).
        guard trusted || BrowserOrigin.admits(client.headers, peer: client.peer) else {
            BrowserOrigin.noteRefused(client.headers)
            stream.send(Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)) { stream.close() }
            return
        }
        // The socket file's: as this user, while SSH clients are, or for
        // Visor.app itself.
        client.trusted = trusts(socketFile: trusted, headers: client.headers)
        let key = ObjectIdentifier(client)
        connections[key] = client
        clientCount = connections.count
        client.onMessage = { [weak self, weak client] envelope in
            guard let self, let client else { return }
            self.handle(envelope, from: client)
        }
        client.onClose = { [weak self] in
            guard let self else { return }
            let gone = self.connections.removeValue(forKey: key)
            self.clientCount = self.connections.count
            if let gone { self.logLeaving(gone) }
            for session in self.sessions { session.subscribers.remove(key) }
        }
        client.start()
    }
}

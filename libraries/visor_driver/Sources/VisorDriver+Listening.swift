// The driver and dispatcher listening before the server they serve is
// there: a restarted server's port is open as soon as its system is set,
// before its sessions are read, so wrappers redialling and runners renewing
// find it at once rather than backing off. What they ask waits until the
// server is given (`serve`), and its driven sessions' moves are known to
// the queue (VisorServer.takeUpDrivenSessions): a renewal is never refused
// for want of them.

import AgentProtocol
import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2
import Synchronization
import VisorAgent
import VisorServer
import VisorSystem

extension VisorDriver {
    @MainActor
    public final class Listening {
        let host: String
        let port: Int
        public let url: String
        let containerURL: String?
        let harness: String
        /// The queue, once listening (made then: jobs.json is found by the
        /// system's folders, set by then).
        private(set) var jobs: JobQueue?
        private var serving: Task<Void, Never>?
        /// The same services at the socket file, while they are served there.
        private var servingSocket: Task<Void, Never>?
        private var lapsing: Task<Void, Never>?
        /// What `stop` ended, until it has ended (`stopped`).
        private var ending: [Task<Void, Never>] = []
        /// Said by `stop`: each gRPC server's body returns, so the server
        /// shuts down gracefully (its listening socket closed first).
        private let stopping = StopSignal()
        /// How long after that its tasks are cancelled, ending the streams
        /// still open (wrappers' long-lived calls).
        static let stopGrace: Duration = .seconds(2)
        private(set) var server: VisorServer?
        private var waiters: [CheckedContinuation<VisorServer, Never>] = []

        /// `url` is this server's address as wrappers and runners reach it;
        /// `containerURL` as containers do (Shireworks' agent-proxy,
        /// `http://visor.agent.internal:<port>`), given to container runners
        /// in place of `url`; nil for the same. `harness` is what its jobs
        /// run ("echo" for a test without a model).
        public init(host: String, port: Int, url: String, containerURL: String? = nil, harness: String = "claude", socket: String? = nil) {
            self.host = host
            self.port = port
            self.url = url
            self.containerURL = containerURL
            self.harness = harness
            self.socket = socket
        }

        /// Where the driver's socket file is, beside the hosts' sockets.
        public static var defaultSocket: String { AgentChildren.driverSocket().path }

        /// A socket file it also listens at, for native sessions' wrappers
        /// (`unix://<path>`, agent_protocol 0.15.0): no port to be had or
        /// lost across a relaunch, and only this user can dial it. Nil: they
        /// dial `url` as before.
        public let socket: String?
        /// Whether the socket file is served: native wrappers are given it
        /// once it is, `url` until then and if it can't be.
        private let socketServing = ServingFlag()

        /// The address native sessions' wrappers are given.
        var nativeURL: String { socket.flatMap { socketServing.on ? "unix://" + $0 : nil } ?? url }

        /// Listens now, if it isn't yet; what is asked waits for `serve`.
        public func listen() {
            guard jobs == nil else { return }
            // Kept beside the sessions, so a restart keeps runners' claims and
            // the moved sessions their agents carry on (JobQueue+Store).
            let file = HostFolders.dataFolder.appendingPathComponent("jobs.json", isDirectory: false)
            // Its agents' tokens are minted with the server's signing keys
            // once it is served (no call is answered before then).
            let jobs = JobQueue(dispatcherURL: url, driverURL: url, containerURL: containerURL, harness: harness, file: file)
            self.jobs = jobs
            // The container driver URL setting still naming MultiPass's
            // name for this driver: deprecated, as the jobs given it are.
            if let named = [url, containerURL ?? ""].first(where: JobQueue.namesMultiPass) {
                Deprecated.multipassName.noted("the driver's address is \(named)")
            }
            if let socket { serveSocket(socket, jobs: jobs) }
            let (host, port, url, containerURL) = (host, port, url, containerURL)
            serving = Task.detached { [self] in
                let services: [any RegistrableRPCService] = [DriverService(listening: self, jobs: jobs), DispatcherService(listening: self, jobs: jobs)]
                // A ping every two minutes on a quiet connection: the relays
                // between a container's wrapper and here (Shireworks'
                // agent-proxy) close one that is quiet for ten (13 Nov: a
                // moved session's wrapper redialled every ten minutes).
                // A port not free yet (a relaunched server's old process
                // still letting it go) is asked for again, once a second for
                // half a minute: a driver that never listens leaves every
                // wrapper redialling into nothing until the next launch.
                var tries = 0
                let stopping = self.stopping
                while !Task.isCancelled, !stopping.said {
                    let serving = ServingFlag()
                    do {
                        let transport = HTTP2ServerTransport.Posix(address: .ipv4(host: host, port: port), transportSecurity: .plaintext,
                                                                   config: .defaults { $0.connection.keepalive.time = .seconds(120) })
                        try await withGRPCServer(transport: transport, services: services) { grpc in
                            // Bound: the body runs beside the binding, so it
                            // waits for the address, which throws for a port
                            // not had.
                            _ = try await grpc.listeningAddress
                            serving.on = true
                            VisorServer.log("agent_protocol: driver and dispatcher on \(host):\(port), as \(url)"
                                + (containerURL.map { ", and to containers as \($0)" } ?? ""))
                            // Until stopped: returning ends the server
                            // gracefully. Never by cancelling its task, which
                            // traps on a connection accepted but not yet taken
                            // (swift-nio#3784: "Deinited NIOAsyncWriter without
                            // calling finish()").
                            await stopping.wait()
                        }
                        return
                    } catch {
                        tries += 1
                        guard !serving.on, tries < Self.bindTries, !Task.isCancelled, !stopping.said else {
                            VisorServer.log("agent_protocol: the driver and dispatcher couldn't serve on \(host):\(port): \(error)")
                            return
                        }
                        if tries == 1 { VisorServer.log("agent_protocol: \(host):\(port) isn't free yet (\(error)): asked for again each second") }
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
            }
        }

        /// The server served from now on: its driven sessions' processes and
        /// its job queue given to it, their moves known to the queue, then
        /// what waited for it let through.
        public func serve(_ server: VisorServer) {
            listen()
            guard self.server == nil, let jobs else { return }
            server.jobs = jobs
            jobs.tokens = server.agentTokens
            jobs.liveSession = { [weak server] id in server?.session(id).map { !$0.info.archived } }
            jobs.moveFailed = { [weak server] session, resume, cwd, why in
                // Its agent has ended: nothing to hand back.
                server?.moveBack(session, resume: resume, cwd: cwd, why: "the move to a runner failed: \(why)", handBack: false)
            }
            jobs.moveStarted = { [weak server] session, agent, conversation in
                server?.drivenAgentStarted(session, agent: agent, conversation: conversation)
            }
            jobs.moveRequeued = { [weak server] session, why in
                server?.drivenAgentRequeued(session, why: why)
            }
            server.drivenProcess = { _ in DrivenProcess() }
            // The agents Visor starts in its Sessions container run what
            // its jobs do.
            server.containerRunner.harness = harness
            // Native sessions' wrappers dial it here, when they dial in: at
            // its socket file once that is served.
            server.nativeWrappers.driverURL = nativeURL
            server.takeUpDrivenSessions()
            self.server = server
            let waiting = waiters
            waiters = []
            for waiter in waiting { waiter.resume(returning: server) }
            // Claims lapse even while no runner asks for work (a runner gone
            // with this server's restart): its sessions are told.
            lapsing = Task { [weak jobs] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    jobs?.releaseLapsed()
                }
            }
        }

        /// How often a port not free yet is asked for, a second apart.
        nonisolated static let bindTries = 30
        /// How often the socket file is tried, half a second apart.
        nonisolated static let socketTries = 5

        /// Whether the gRPC server got as far as serving: a failure after
        /// that isn't a port taken, and isn't asked again.
        /// Said once, and waited for: `stop`'s word to the servers.
        final class StopSignal: Sendable {
            private let state = Mutex<(said: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

            var said: Bool { state.withLock { $0.said } }

            func say() {
                let waiting = state.withLock { state in
                    state.said = true
                    defer { state.waiting = [] }
                    return state.waiting
                }
                for continuation in waiting { continuation.resume() }
            }

            /// Returns once said (at once, if it has been).
            func wait() async {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let now = state.withLock { state in
                        if state.said { return true }
                        state.waiting.append(continuation)
                        return false
                    }
                    if now { continuation.resume() }
                }
            }
        }

        final class ServingFlag: Sendable {
            private let value = Mutex(false)
            var on: Bool {
                get { value.withLock { $0 } }
                set { value.withLock { $0 = newValue } }
            }
        }

        /// A runner token for this server's own runner, named `runner` (the
        /// native runner, in this process): held in memory, new each start,
        /// so it claims whether or not the server requires runner tokens.
        /// Nil before the server is served.
        public func runnerToken(for runner: String) -> String? {
            server?.runnerTokens.issueOwn(for: runner)
        }

        /// No longer listening, and its claims no longer lapsing: for a test
        /// that serves a server of its own.
        func stop() {
            // Each server's body returns, so it shuts down gracefully; its
            // task is cancelled a moment later, for the streams still open.
            stopping.say()
            let tasks = [serving, servingSocket].compactMap { $0 }
            Task.detached {
                try? await Task.sleep(for: Self.stopGrace)
                for task in tasks { task.cancel() }
            }
            ending += tasks
            serving = nil
            servingSocket = nil
            lapsing?.cancel()
            lapsing = nil
        }

        /// Once what `stop` cancelled has ended: its port and its socket
        /// file let go, so another listener in this process can take them
        /// with nothing of this one's still closing under it.
        /// Waited for at most `within`: a graceful shutdown may wait on a
        /// stream still open. Whether it ended.
        @discardableResult
        func stopped(within: Duration = .seconds(10)) async -> Bool {
            let tasks = ending
            ending = []
            return await withTaskGroup(of: Bool.self) { group in
                group.addTask { for task in tasks { await task.value }; return true }
                group.addTask { try? await Task.sleep(for: within); return false }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
        }

        /// The driver and dispatcher served at the socket file too: an old
        /// one there (the last launch's) taken away first, its folder made
        /// for this user alone, the file itself this user's alone once
        /// bound. Served, native wrappers started from then on are given it;
        /// one that can't be leaves them on `url`.
        private func serveSocket(_ path: String, jobs: JobQueue) {
            let flag = socketServing
            let stopping = self.stopping
            servingSocket = Task.detached { [self] in
                let services: [any RegistrableRPCService] = [DriverService(listening: self, jobs: jobs), DispatcherService(listening: self, jobs: jobs)]
                let folder = (path as NSString).deletingLastPathComponent
                // Tried again a few times: a wrapper already running was
                // given this file, and dials nothing else, so one failed bind
                // (the socket file taken away under it) would strand it.
                for attempt in 1...Self.socketTries where !Task.isCancelled && !stopping.said {
                    do {
                        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                                attributes: [.posixPermissions: 0o700])
                        // Bound at a name of its own, then renamed onto
                        // `path` at once (atomically replacing whatever was
                        // there): the listener's teardown removes the name
                        // it bound, so an old driver's (restarts can
                        // overlap) never takes away a newer one's socket
                        // file, and there's no moment with none at `path`.
                        let bound = path + "." + String(UInt32.random(in: 0...UInt32.max), radix: 36)
                        let transport = HTTP2ServerTransport.Posix(address: .unixDomainSocket(path: bound), transportSecurity: .plaintext,
                                                                   config: .defaults { $0.connection.keepalive.time = .seconds(120) })
                        try await withGRPCServer(transport: transport, services: services) { grpc in
                            _ = try await grpc.listeningAddress
                            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bound)
                            guard rename(bound, path) == 0 else {
                                let why = String(cString: strerror(errno))
                                try? FileManager.default.removeItem(atPath: bound)
                                throw SocketRenameFailure(why: "\(bound) couldn't be renamed to \(path): \(why)")
                            }
                            flag.on = true
                            VisorServer.log("agent_protocol: the driver at \(path) too, for native sessions' wrappers")
                            await MainActor.run { self.server?.nativeWrappers.driverURL = self.nativeURL }
                            await stopping.wait()
                        }
                        break
                    } catch {
                        let last = attempt == Self.socketTries || flag.on
                        VisorServer.log("agent_protocol: the driver couldn't serve at \(path) (\(error))"
                            + (last ? ": native wrappers dial its port" : "; trying again (\(attempt) of \(Self.socketTries))"))
                        if last { break }
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                }
                flag.on = false
                await MainActor.run { self.server?.nativeWrappers.driverURL = self.nativeURL }
            }
        }

        /// The server, once it is served.
        func ready() async -> VisorServer {
            if let server { return server }
            return await withCheckedContinuation { waiters.append($0) }
        }
    }
}

/// A socket file bound at its own name that couldn't take the driver's.
struct SocketRenameFailure: Error, CustomStringConvertible {
    let why: String
    var description: String { why }
}

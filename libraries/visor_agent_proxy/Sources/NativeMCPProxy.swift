// The native sessions' MCP proxy (Logan, 2026-11-18: MultiPass is archived once nothing needs it): moved from
// MultiPass's MCPProxy. Every native Visor session's MCP servers point here, on loopback (Visor's `mcpEndpoints`,
// 127.0.0.1:7439/mcp/<name>). A call carrying the sessions' token (`X-Visor-Proxy`) goes on to the named endpoint with
// the secret headers agent-proxy keeps (its Keychain's, never a session's), and its answer comes back as it comes
// (JSON, or SSE). Containers don't come this way: theirs is the relay listener's `/mcp/<name>` (MCPAnswering).
// In Visor (moved from Shireworks' v0.15.1, 19 Nov 2026) its upstreams are ServerSettings' `agentProxy.mcp`, its
// token and their secret headers Visor's secrets.
// From 0.66 a name may also be answered in-process (InProcessMCP: gh_mcp, folded in at `/mcp/gh`), where no upstream
// of that name is configured: an upstream wins, so moving gh_mcp from its own listener (7470) in is a settings change.
// From 0.72.1 the Sessions container's agents reach it too, through the relay's dial-in `mcp.agent.internal:80`
// (DialIn.passThrough), with no sessions' token of theirs: a call shows its agent's own token (`agentSession`, Visor's
// container runner: a JWT for `visor.runner-agent`, minted for MCP alone, naming an agent running now), and goes on as
// that token's session (CLIENT_ID, and an upstream's `$SESSION_ID` headers, are agent-proxy's to set, never the
// caller's word). Only on the servers containers are given (`containerServers`: Nimbus's, Logan, 25 Nov 2026); any
// other path is refused them (403). gh in a container is the gh CLI through the GitHub gate, oss is retired, and
// Shireworks' is Nimbus's now.
// The server's word waits on its main actor while the call holds one of the `maxConnections` places, so a token is
// checked here first (`agentTokenCheck`: signed with a live key of the server's, for `visor.runner-agent`, unexpired),
// one that fails refused at once (401), and at most `maxVouches` calls wait at a time, any more refused at once (503):
// forged tokens can't fill the places (NCH's check of #536).
// A call refused 401 is said in the log (`log`), once for each agent (the `agent` its token claims, unverified) and
// reason until a call of that agent is taken again: no header, a token past its end, one not this server's, one of no
// agent running now, or no answer in time. Never the token (on the Mini, 0.72.3: a container agent's hour-long token
// ended under it and every Nimbus call was refused, with nothing in the log to say why).

import CAgentProxyPOSIX
import Foundation

public final class NativeMCPProxy: Sendable {
    /// The header a call carries the sessions' token in, as MultiPass read it.
    public static let tokenHeader = "X-Visor-Proxy"
    /// The servers the Sessions container's agents are given, by name (`/mcp/<name>`): Nimbus's (Logan, 25 Nov
    /// 2026: "agents can talk to the visor and nimbus mcps", gh the CLI through the GitHub gate, oss gone), and the
    /// Mini's devices-only Nimbus beside it, `nimbus-devices`, which lends the lab's phones (`platform: device`) while
    /// the MacBook's lends VMs and containers (Nimbus, 27 Nov 2026; one surface again once Nimbus forwards device
    /// leases itself). A container agent's call to any other is refused, and its Claude is told of no other
    /// (ContainerClaudeMCP).
    public static let containerServers: Set<String> = ["nimbus", "nimbus-devices"]

    /// An MCP server calls are passed on to: its name (`/mcp/<name>`), its HTTP(S) address, its headers, the names
    /// of those whose values are secrets (kept by agent-proxy), and the tools it keeps from sessions.
    public struct Endpoint: Codable, Equatable, Sendable {
        public var name: String
        public var url: String
        public var headers: [String: String]
        public var secretHeaders: [String]
        /// Tools no session is given: left out of `tools/list`, and a call of one refused here, never passed on.
        public var withheldTools: [String]
        /// The host (and port) container agents reach this server's own URLs at, through a dial-in: sent as
        /// X-Forwarded-Host (and X-Forwarded-Proto `http`) on their calls alone. Nil: none sent.
        public var containerHost: String?
        /// The sessions it's for, by id; nil: every one that reaches it.
        public var sessions: [String]?
        /// Never reached at an address of this computer's own, each looked at as it's connected to.
        public var elsewhereOnly: Bool
        /// For the admin container and nowhere else (its entry says): each tool called goes to the admin trail (AdminMCP).
        public var adminAlone: Bool

        public init(name: String, url: String, headers: [String: String] = [:], secretHeaders: [String] = [], withheldTools: [String] = [],
                    containerHost: String? = nil, sessions: [String]? = nil, elsewhereOnly: Bool = false, adminAlone: Bool = false) {
            self.adminAlone = adminAlone
            self.elsewhereOnly = elsewhereOnly
            self.name = name
            self.sessions = sessions
            self.url = url
            self.headers = headers
            self.secretHeaders = secretHeaders
            self.withheldTools = withheldTools
            self.containerHost = containerHost
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            url = try c.decode(String.self, forKey: .url)
            headers = try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
            secretHeaders = try c.decodeIfPresent([String].self, forKey: .secretHeaders) ?? []
            withheldTools = try c.decodeIfPresent([String].self, forKey: .withheldTools) ?? []
            containerHost = try c.decodeIfPresent(String.self, forKey: .containerHost)
            sessions = try c.decodeIfPresent([String].self, forKey: .sessions)
            elsewhereOnly = try c.decodeIfPresent(Bool.self, forKey: .elsewhereOnly) ?? false
            adminAlone = try c.decodeIfPresent(Bool.self, forKey: .adminAlone) ?? false
        }
    }

    public let port: UInt16
    private let listener: ListeningSocket
    private let endpoints: @Sendable () -> [Endpoint]
    /// Whether a token is the sessions'.
    private let admits: @Sendable (String) -> Bool
    /// A secret header's value, by its endpoint and name.
    private let secret: @Sendable (_ endpoint: String, _ header: String) -> String?
    /// The most calls answered at once (a thread each), as the relay caps its streams; more are refused with 503.
    public let maxConnections: Int
    /// The calls being answered.
    private let open = Locked(0)
    /// The MCP servers answered here, in this process, by name (`/mcp/<name>`), where no upstream has that name.
    private let inProcess: [String: any InProcessMCP]
    /// The tools each of those keeps from the sessions, as an upstream's `withheldTools`.
    private let inProcessWithheld: [String: Set<String>]
    /// The session a container agent's own token acts as, while its agent runs (nil for any other token). None: only
    /// the sessions' token is taken.
    private let agentSession: (@Sendable (String) async -> String?)?
    /// Whether a token may be a container agent's, said here at once with no wait (the server's keys: its signature,
    /// audience and end); nil: not asked, `agentSession` alone says.
    private let agentTokenCheck: (@Sendable (String) -> Bool)?
    /// Who a call is from: a native session (the sessions' token), or a container agent of the Sessions
    /// container or the admin container (its own token, the server saying which).
    public enum Caller: Sendable, Equatable {
        case native, sessions, admin
    }

    /// The servers a container agent's call may reach, asked at each call, for its container (`containerServers`
    /// and agent-proxy's MCP entries for that container; `containerServers` alone unless the host or a test says).
    private let agentServers: @Sendable (Caller) -> Set<String>
    /// agent-proxy's MCP entries for a caller, asked at each call (none unless the host says): an entry for the
    /// admin container alone is never one a native session or the Sessions container reaches.
    private let entryEndpoints: @Sendable (Caller) -> [Endpoint]
    /// The admin container's agents' calls (AdminMCP): the admin key on its endpoints, each tool call to the trail.
    private let admin: AdminMCP?
    /// Whether a late answer to `isAdmin` was said in the log since the last one in time.
    private let adminTimeoutSaid = Locked(false)
    /// How long a call waits to hear whether a token is a container agent's.
    static let agentSessionWithin: DispatchTimeInterval = .seconds(10)
    /// The most calls waiting at once to hear whether a token is a container agent's; another is refused with 503.
    public let maxVouches: Int
    /// The calls waiting so.
    private let vouching = Locked(0)
    /// What an https server is reached with; nil: none is.
    private let tls: UpstreamTLS?
    /// Where a refused call is said (agent-proxy's log); none: not said.
    private let log: (@Sendable (String) -> Void)?
    /// The refusals said already, by agent and reason (`refusalKey`).
    private let refusalsSaid = Locked<Set<String>>([])
    /// The most refusals remembered as said: past it, they're forgotten, and each is said once more.
    static let maxRefusalsSaid = 256

    public static let defaultMaxConnections = 64
    public static let defaultMaxVouches = 8

    /// Listening on loopback `port` alone: a call without the sessions' token, or a container agent's own (`agentSession`
    /// names its session, once `agentTokenCheck` lets it be asked), is refused. Nil when the port can't be had.
    public init?(port: UInt16, endpoints: @escaping @Sendable () -> [Endpoint], admits: @escaping @Sendable (String) -> Bool,
                 secret: @escaping @Sendable (_ endpoint: String, _ header: String) -> String?,
                 inProcess: [String: any InProcessMCP] = [:], inProcessWithheld: [String: [String]] = [:],
                 agentSession: (@Sendable (String) async -> String?)? = nil,
                 agentTokenCheck: (@Sendable (String) -> Bool)? = nil,
                 agentServers: @escaping @Sendable (Caller) -> Set<String> = { _ in NativeMCPProxy.containerServers },
                 entryEndpoints: @escaping @Sendable (Caller) -> [Endpoint] = { _ in [] },
                 maxConnections: Int = NativeMCPProxy.defaultMaxConnections,
                 maxVouches: Int = NativeMCPProxy.defaultMaxVouches,
                 admin: AdminMCP? = nil, tls: UpstreamTLS? = try? UpstreamTLS(),
                 log: (@Sendable (String) -> Void)? = nil) {
        agent_proxy_ignore_broken_pipes()
        let listener = agent_proxy_listen(port, 0)
        guard listener >= 0, let listener = ListeningSocket(listener) else { return nil }
        self.port = port
        self.listener = listener
        self.endpoints = endpoints
        self.admits = admits
        self.secret = secret
        self.inProcess = inProcess
        self.inProcessWithheld = inProcessWithheld.mapValues(Set.init)
        self.agentSession = agentSession
        self.agentTokenCheck = agentTokenCheck
        self.agentServers = agentServers
        self.entryEndpoints = entryEndpoints
        self.admin = admin
        self.tls = tls
        self.maxConnections = maxConnections
        self.maxVouches = maxVouches
        self.log = log
    }

    public func start() {
        listener.start { [self] client in
            guard opened() else {
                Self.reply(client, "503 Service Unavailable", "Too many calls at once.")
                close(client)
                return
            }
            Thread.detachNewThread { [self] in
                agent_proxy_set_receive_timeout(client, 30)
                answer(client)
                close(client)
                closed()
            }
        }
    }

    /// One more call counted, if there's room for it.
    private func opened() -> Bool {
        open.withLock { open in
            guard open < maxConnections else { return false }
            open += 1
            return true
        }
    }

    private func closed() {
        open.withLock { $0 -= 1 }
    }

    public func stop() {
        listener.stop()
        tls?.stop()
    }

    /// A request as it came: its line, its headers (as given), its body.
    struct Request {
        var method: String
        var path: String
        var headers: [(name: String, value: String)]
        var body: Data

        func header(_ name: String) -> String? { headers.first { $0.name.lowercased() == name.lowercased() }?.value }
    }

    /// The most a call's head and body may be.
    static let maxHead = 1 << 20
    static let maxBody = 8 << 20

    /// The request on `connection`, up to its body's length; nil for one that isn't HTTP, or is too large.
    static func read(_ connection: Int32) -> Request? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 << 10)
        let blank = Data("\r\n\r\n".utf8)
        while data.range(of: blank) == nil {
            let count = buffer.withUnsafeMutableBytes { Foundation.read(connection, $0.baseAddress, $0.count) }
            if count <= 0 || data.count > maxHead { return nil }
            data.append(contentsOf: buffer[0..<count])
        }
        guard let end = data.range(of: blank) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let headers = lines.dropFirst().compactMap { line -> (name: String, value: String)? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        var body = Data(data[end.upperBound...])
        let length = headers.first { $0.name.lowercased() == "content-length" }.flatMap { Int($0.value) } ?? 0
        guard length <= maxBody else { return nil }
        while body.count < length {
            let count = buffer.withUnsafeMutableBytes { Foundation.read(connection, $0.baseAddress, $0.count) }
            if count <= 0 { break }
            body.append(contentsOf: buffer[0..<count])
        }
        return Request(method: String(parts[0]), path: String(parts[1]), headers: headers, body: body)
    }

    static func reply(_ connection: Int32, _ status: String, _ text: String) {
        let body = Data(text.utf8)
        send(connection, Data("HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body)
    }

    static func send(_ connection: Int32, _ data: Data) {
        var sent = 0
        while sent < data.count {
            let wrote = data.withUnsafeBytes { Foundation.write(connection, $0.baseAddress! + sent, data.count - sent) }
            if wrote <= 0 { return }
            sent += wrote
        }
    }

    /// The headers a call goes on with: its own (a session sends its plain ones, CLIENT_ID among them), but those of
    /// the hop, the token and any named as the endpoint's plain or secret ones (the caller's own never sits beside
    /// agent-proxy's), then the endpoint's plain ones (Visor's settings name them), then its secret ones. A plain one
    /// whose value names the session (`$SESSION_ID`, as MultiPass's runner.json kept CLIENT_ID) is the session's to
    /// send, filled in by Visor's server: it neither stands in for the session's nor goes on as it's written. For a
    /// container agent's call (`session`, its token's), those are agent-proxy's to fill: `$SESSION_ID` its session, and
    /// one naming anything else of the session (its title, its repository) left out, the caller's own never sent on.
    func forwarded(_ request: Request, to endpoint: Endpoint, host: String, session: String? = nil,
                   overriding: [String: String] = [:]) -> [(name: String, value: String)] {
        var plain = endpoint.headers.filter { !$0.value.contains("$SESSION_") }
        var sessions: [String] = []
        if let session {
            let named = endpoint.headers.filter { $0.value.contains("$SESSION_") }
            sessions = named.keys.map { $0.lowercased() }
            for (name, value) in named {
                let filled = value.replacingOccurrences(of: "$SESSION_ID", with: session)
                if !filled.contains("$SESSION_") { plain[name] = filled }
            }
        }
        // A header overridden (the admin key's Authorization) goes as given alone: neither the endpoint's own nor the caller's.
        let overridden = Set(overriding.keys.map { $0.lowercased() })
        plain = plain.filter { !overridden.contains($0.key.lowercased()) }
        // The caller's own X-Forwarded-* never go on (a guest's would say where Nimbus' URLs point): only agent-proxy's.
        let dropped = Set(["host", "connection", "content-length", "transfer-encoding", "keep-alive", Self.tokenHeader.lowercased()]
            + Self.forwardedHeaders
            + endpoint.secretHeaders.map { $0.lowercased() } + plain.keys.map { $0.lowercased() } + sessions + overridden)
        var headers = request.headers.filter { !dropped.contains($0.name.lowercased()) }
        headers.append(("Host", host))
        for (name, value) in plain.sorted(by: { $0.key < $1.key }) where !value.contains(where: \.isNewline) {
            headers.append((name, value))
        }
        for name in endpoint.secretHeaders where !overridden.contains(name.lowercased()) {
            if let value = secret(endpoint.name, name) { headers.append((name, value)) }
        }
        for (name, value) in overriding.sorted(by: { $0.key < $1.key }) { headers.append((name, value)) }
        // A container agent's call: where the guest reaches this server's own URLs (containerHost, a dial-in's).
        if session != nil, let containerHost = endpoint.containerHost, !containerHost.isEmpty, !containerHost.contains(where: \.isNewline) {
            headers.append(("X-Forwarded-Host", containerHost))
            headers.append(("X-Forwarded-Proto", "http"))
        }
        headers.append(("Content-Length", String(request.body.count)))
        headers.append(("Connection", "close"))
        return headers
    }

    private func answer(_ client: Int32) {
        guard var request = Self.read(client) else { return }
        // The token as X-Visor-Proxy; else a container agent's own as a bearer (`Authorization: Bearer`), as Codex
        // sends it (its MCP's bearer_token_env_var): never the sessions' token, as a native call's Authorization goes on
        // to its upstream, and a container agent's is taken off (asSession).
        let shown = request.header(Self.tokenHeader)
        guard let token = shown ?? Self.bearer(in: request) else {
            logRefusal(.noHeader, token: nil, path: request.path)
            return Self.reply(client, "401 Unauthorized", "No sessions' token for this proxy.")
        }
        // The sessions' token (a native session's call, through Visor's server), else a container agent's own.
        var session: String?
        var adminKey: String?
        var caller = Caller.native
        if shown == nil || !admits(token) {
            let agents: String
            switch agentsSession(of: token) {
            case .session(let named):
                agents = named
                forgetRefusals(of: token)
            case .refused(let refusal):
                logRefusal(refusal, token: token, path: request.path)
                return Self.reply(client, "401 Unauthorized", "No sessions' token for this proxy.")
            case .busy: return Self.reply(client, "503 Service Unavailable", "Too many container agents' tokens being checked at once.")
            }
            // Its container, as the server says (never what the guest says).
            caller = admin != nil && isAdmin(token) ? .admin : .sessions
            // A container's agent reaches the servers its container is given alone.
            guard agentServers(caller).contains(Self.serverName(request.path)) else {
                return Self.reply(client, "403 Forbidden", "This MCP server isn't one this container's agents are given.")
            }
            session = agents
            request = Self.asSession(request, agents)
            // An admin container agent's call to an admin endpoint: the admin key, where one is kept.
            if caller == .admin, let admin, admin.endpoints.contains(Self.serverName(request.path)), let key = admin.key(), !key.isEmpty {
                adminKey = key
            }
        }
        // Bodies are read by Content-Length alone: a chunked one would go on cut short.
        guard request.header("transfer-encoding") == nil else {
            return Self.reply(client, "411 Length Required", "Send the body with a Content-Length.")
        }
        answerMCP(client, request, session: session, adminKey: adminKey, caller: caller)
    }

    /// Whether the server says `token` is an admin container agent's (AdminMCP), waited for on this call's own thread
    /// at most `agentSessionWithin`: not said in time is no.
    private func isAdmin(_ token: String) -> Bool {
        guard let admin else { return false }
        let found = Locked(false)
        let done = DispatchSemaphore(value: 0)
        Task {
            let said = await admin.isAdmin(token)
            found.withLock { $0 = said }
            done.signal()
        }
        guard done.wait(timeout: .now() + Self.agentSessionWithin) == .success else {
            // The safe way, but never silently: said once, until the server answers in time again.
            if adminTimeoutSaid.withLock({ said in defer { said = true }; return !said }) {
                log?("the MCP pass-through didn't use the admin key on an admin container agent's call: the server didn't say in time "
                     + "whether its token is an admin agent's (the ordinary credential went instead; said once until it answers in time)")
            }
            return false
        }
        adminTimeoutSaid.withLock { $0 = false }
        return found.withLock { $0 }
    }

    /// What's said of a token that isn't the sessions'.
    enum Vouch: Equatable {
        /// A container agent's own: the session it acts as.
        case session(String)
        /// No one's (or not said in time), and why.
        case refused(Refusal)
        /// Not asked: `maxVouches` calls wait already.
        case busy
    }

    /// The session `token` acts as, when it's a container agent's own (`agentSession` says, on a task of its own while
    /// this call's thread waits, at most `agentSessionWithin`); refused for any other, or with nothing to ask. Only a
    /// JWT's shape that `agentTokenCheck` lets through is asked, by at most `maxVouches` calls at once.
    private func agentsSession(of token: String) -> Vouch {
        guard let agentSession, Self.isJWTShaped(token) else { return .refused(.notAgents) }
        // A forged, expired or another server's token is refused here, at once, never waited on.
        if let agentTokenCheck, !agentTokenCheck(token) { return .refused(Self.hasEnded(token) ? .expired : .notThisServers) }
        let room = vouching.withLock { waiting in
            guard waiting < maxVouches else { return false }
            waiting += 1
            return true
        }
        guard room else { return .busy }
        defer { vouching.withLock { $0 -= 1 } }
        let found = Locked<String?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task {
            let session = await agentSession(token)
            found.withLock { $0 = session }
            done.signal()
        }
        guard done.wait(timeout: .now() + Self.agentSessionWithin) == .success else { return .refused(.unanswered) }
        guard let session = found.withLock({ $0 }) else { return .refused(Self.hasEnded(token) ? .expired : .notRunning) }
        return .session(session)
    }

    /// Why a call was refused (401), as the log says it.
    enum Refusal: String, Equatable, Sendable {
        case noHeader = "it shows no token (no X-Visor-Proxy header, nor a bearer)"
        case notAgents = "its token is neither the sessions' nor shaped as a container agent's"
        case expired = "its token has expired"
        case notThisServers = "its token isn't one of this server's (its key, signature, issuer or audience)"
        case notRunning = "its token names no agent running in the Sessions container now (ended or let go, its session gone, or not its own)"
        case unanswered = "the server didn't say whose its token is in time"
    }

    /// A refused call said in the log, never its token: once for each agent its token claims (unverified: only to tell
    /// one agent's refusals from another's) and reason, until a call of that agent is taken again (`forgetRefusals`).
    func logRefusal(_ refusal: Refusal, token: String?, path: String) {
        guard let log else { return }
        let agent = token.map(Self.claimedAgent) ?? ""
        let first = refusalsSaid.withLock { known in
            if known.count >= Self.maxRefusalsSaid { known.removeAll() }
            return known.insert(Self.refusalKey(agent: agent, refusal)).inserted
        }
        guard first else { return }
        let server = Self.shown(Self.serverName(path))
        log("the MCP pass-through refused a call" + (server.isEmpty ? "" : " to /mcp/\(server)")
            + (agent.isEmpty ? "" : " of agent \(agent)") + " (401): \(refusal.rawValue); said once until its agent's next call is taken")
    }

    /// A container agent's call taken: its refusals, said before, are said again if they come again.
    private func forgetRefusals(of token: String) {
        guard log != nil else { return }
        let agent = Self.claimedAgent(token)
        guard !agent.isEmpty else { return }
        refusalsSaid.withLock { known in known = known.filter { !$0.hasPrefix(agent + " ") } }
    }

    static func refusalKey(agent: String, _ refusal: Refusal) -> String {
        (agent.isEmpty ? "-" : agent) + " " + refusal.rawValue
    }

    /// `token`'s payload's claims, read without its signature checked (only to say why it was refused).
    static func claims(of token: String) -> [String: Any]? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var text = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// The agent `token` claims to be (unverified), as the log shows it; "" for none.
    static func claimedAgent(_ token: String) -> String {
        (claims(of: token)?["agent"] as? String).map(shown) ?? ""
    }

    /// Whether `token` says it has ended (its `exp`, unverified: one that says so is refused, whoever signed it).
    static func hasEnded(_ token: String, now: Date = Date()) -> Bool {
        guard let ended = (claims(of: token)?["exp"] as? NSNumber)?.doubleValue else { return false }
        return ended <= now.timeIntervalSince1970
    }

    /// The caller's word as the log shows it: lower-case letters, digits and hyphens, at most 64 of them.
    static func shown(_ text: String) -> String {
        String(text.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }.prefix(64))
    }

    /// The server a call's path names: `/mcp/<name>`'s name, up to a `?` or `/`; "" for any other path.
    static func serverName(_ path: String) -> String {
        path.hasPrefix("/mcp/") ? String(path.dropFirst(5).prefix { $0 != "?" && $0 != "/" }) : ""
    }

    /// Whether `token` is shaped as a JWT (three parts, none empty): only such a token is asked about.
    static func isJWTShaped(_ token: String) -> Bool {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty }
    }

    /// The forwarding headers a caller may never set (agent-proxy's alone, from containerHost).
    /// The token a request shows as `Authorization: Bearer <token>`, if any.
    static func bearer(in request: Request) -> String? {
        guard let value = request.header("Authorization")?.trimmingCharacters(in: .whitespaces) else { return nil }
        let parts = value.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = parts[1].trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    static let forwardedHeaders = ["x-forwarded-host", "x-forwarded-proto", "x-forwarded-for", "x-forwarded-port", "forwarded"]

    /// A container agent's call, as its token's `session`'s: whatever CLIENT_ID it sent (in any case, or as CLIENT-ID)
    /// taken off, and its session's own put in its place, so gh_mcp, and an upstream, know it by its token alone. Its
    /// `Authorization` (its token again, as a bearer's, for Claude Code: DrivenMCP) taken off too: an upstream's own
    /// is agent-proxy's to add.
    static func asSession(_ request: Request, _ session: String) -> Request {
        var request = request
        request.headers.removeAll { ["client-id", "authorization"].contains($0.name.lowercased().replacingOccurrences(of: "_", with: "-")) }
        request.headers.append((name: "CLIENT_ID", value: session))
        return request
    }

    /// A call to `/mcp/<name>`: passed on to that MCP server with its secret headers, a withheld tool refused; or, with
    /// no upstream of that name, answered by the one served here of that name. `session`: a container agent's call, as
    /// its token's session.
    func answerMCP(_ client: Int32, _ request: Request, session: String? = nil, adminKey: String? = nil, caller: Caller = .native) {
        var request = request
        let name = Self.serverName(request.path)
        guard let endpoint = endpoints().first(where: { $0.name == name }) ?? entryEndpoints(caller).first(where: { $0.name == name }) else {
            guard let server = inProcess[name] else { return Self.reply(client, "404 Not Found", "No MCP server \(name).") }
            // Its withheld tools kept from the sessions as an upstream's are: a call refused, the listing without them.
            let withheld = inProcessWithheld[name] ?? []
            var listing = false
            if !withheld.isEmpty {
                switch Self.checked(request, withheld: withheld) {
                case .refused(let error): return Self.send(client, Self.jsonAnswer(error))
                case .passed(let body, let lists):
                    request.body = body
                    listing = lists
                }
            }
            let answer = Self.answered(request, by: server)
            return Self.send(client, listing ? Self.withoutTools(withheld, in: answer) : answer)
        }
        // An admin session's call the trail keeps: one with the admin key, or to a server for the admin container alone.
        let kept = adminKey != nil || (caller == .admin && endpoint.adminAlone)
        let tools = kept ? AdminMCPCall.tools(in: request.body) : []
        func record(status: Int = 0, _ note: String = "") {
            guard !tools.isEmpty, let admin, let session else { return }
            admin.called(AdminMCPCall(session: session, endpoint: name, tools: tools, status: status, note: note, withAdminKey: adminKey != nil))
        }
        // For named sessions alone: the caller's is its token's, never its own word; a native call's isn't known here.
        if let named = endpoint.sessions, !(session.map(named.contains) ?? false) {
            record("refused: not one of its sessions")
            return Self.reply(client, "403 Forbidden", "The MCP server \(name) is for the sessions its owner named, and this one isn't among them. "
                + "The computer's owner can add it in Visor's Settings, Proxy & MCP Servers.")
        }
        // As it's said in an answer or the log: a key may be in the rest of it.
        let shown = Self.shownAddress(endpoint.url)
        guard let url = URLComponents(string: endpoint.url), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host else {
            return Self.reply(client, "502 Bad Gateway", "\(shown) is not an HTTP address.")
        }
        let secure = scheme == "https"
        let withheld = Set(endpoint.withheldTools)
        var listing = false
        if !withheld.isEmpty {
            switch Self.checked(request, withheld: withheld) {
            case .refused(let error):
                record("refused: a tool kept from sessions")
                return Self.send(client, Self.jsonAnswer(error))
            case .passed(let body, let lists):
                request.body = body
                listing = lists
            }
        }
        let port = url.port ?? (secure ? 443 : 80)
        guard let wire = UInt16(exactly: port) else { return Self.reply(client, "502 Bad Gateway", "\(shown) names no port.") }
        var connected = Self.connectUpstream(host, wire, elsewhereOnly: endpoint.elsewhereOnly)
        if secure, let socket = connected.socket {
            if let tls { connected = tls.open(socket, host: host) } else {
                close(socket)
                connected = (nil, "TLS can't be had here")
            }
        }
        guard let upstream = connected.socket else {
            record("not reached")
            log?("the MCP pass-through couldn't reach /mcp/\(name) at \(shown): \(connected.why)")
            return Self.reply(client, "502 Bad Gateway", "\(shown) doesn't answer: \(connected.why).")
        }
        defer { close(upstream) }
        // A call's answer given up on after `upstreamPatience` of silence, so
        // an upstream that went away mid-call (a restart, a computer gone)
        // frees this call's place and descriptors. An MCP session's GET
        // (its stream of the server's own messages) may stay quiet for long.
        if request.method != "GET" { agent_proxy_set_receive_timeout(upstream, Self.upstreamPatience) }
        let path = (url.percentEncodedPath.isEmpty ? "/" : url.percentEncodedPath) + (url.percentEncodedQuery.map { "?" + $0 } ?? "")
        var head = "\(request.method) \(path) HTTP/1.1\r\n"
        // The admin key in place of the endpoint's own Authorization: the admin container's agent's call alone.
        let overriding = adminKey.map { ["Authorization": "Bearer " + $0] } ?? [:]
        let named = secure && port == 443 ? host : "\(host):\(port)"
        for header in forwarded(request, to: endpoint, host: named, session: session, overriding: overriding) {
            // No line break in a header: it would be another header, or another request.
            guard !(header.name + header.value).unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) else {
                return Self.reply(client, "400 Bad Request", "A header with a line break.")
            }
            head += "\(header.name): \(header.value)\r\n"
        }
        Self.send(upstream, Data((head + "\r\n").utf8) + request.body)
        // The answer as it went by, for the trail to say whether the tool failed: looked at here, then gone.
        var heard = Data()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        var held = Data()
        var first = Data()
        var opening = Data()
        var begun = false
        while true {
            let count = buffer.withUnsafeMutableBytes { Foundation.read(upstream, $0.baseAddress, $0.count) }
            if count <= 0 { break }
            if !tools.isEmpty, heard.count <= AdminMCPCall.mostHeard { heard.append(contentsOf: buffer[0..<count]) }
            if first.count < 32 { first.append(contentsOf: buffer[0..<min(count, 32 - first.count)]) }
            // Its status first. A redirect isn't handed on: a caller that followed it would take its token there.
            if !begun {
                opening.append(contentsOf: buffer[0..<count])
                guard opening.count >= "HTTP/1.1 200".utf8.count else { continue }
                let status = Self.status(of: Data(opening.prefix(32)))
                guard !(300..<400).contains(status) else {
                    record(status: status, "not followed")
                    return Self.reply(client, "502 Bad Gateway", "\(shown) sent this to another address (\(status)). If it has moved, change its address.")
                }
                begun = true
                if listing { held = opening } else { Self.send(client, opening) }
                continue
            }
            if listing { held.append(contentsOf: buffer[0..<count]) } else { Self.send(client, Data(buffer[0..<count])) }
        }
        if !begun, !opening.isEmpty { Self.send(client, opening) }
        if listing { Self.send(client, Self.withoutTools(withheld, in: held)) }
        // An admin call's tools, to the trail once answered: their names and what came of it, never what was sent.
        if !tools.isEmpty { record(status: Self.status(of: first), AdminMCPCall.failed(in: heard) ? "the tool failed" : "") }
    }

    /// How long an upstream's answer to a call may be silent, in seconds: longer than any tool's own limit (Nimbus'
    /// exec waits 600 s by default).
    static let upstreamPatience: Int32 = 900

    /// A connection to an upstream, made afresh: each call has its own, so nothing of an earlier one (an upstream
    /// since restarted, an address since changed) is kept. One that fails is tried once more, its name resolved again,
    /// after a moment (an upstream still coming up). `elsewhereOnly`: each address looked at as it's connected to, and
    /// none of this computer's own taken. The socket, or why there is none.
    static func connectUpstream(_ host: String, _ port: UInt16, pause: Double = 0.5, elsewhereOnly: Bool = false) -> (socket: Int32?, why: String) {
        var why = ""
        for attempt in 0..<2 {
            if attempt > 0 { Thread.sleep(forTimeInterval: pause) }
            let upstream = elsewhereOnly ? agent_proxy_connect_tcp_egress(host, port, nil, 1) : agent_proxy_connect_tcp(host, port)
            if upstream >= 0 { return (upstream, "") }
            if elsewhereOnly, errno == EACCES {
                return (nil, "it leads to this computer itself, where a server an admin session added is never reached. The computer's owner can allow it "
                    + "in Visor's Settings, Proxy & MCP Servers")
            }
            why = connectFailure(errno: errno, resolve: agent_proxy_last_resolve_failure(), privateFailure: agent_proxy_last_failure_private() == 1)
        }
        return (nil, why)
    }

    /// `url` without a user, a password, a query or a fragment.
    static func shownAddress(_ url: String) -> String {
        guard var parts = URLComponents(string: url) else { return "an address that can't be read" }
        (parts.user, parts.password, parts.query, parts.fragment) = (nil, nil, nil, nil)
        return parts.string ?? "an address that can't be read"
    }

    /// Why a connection failed, in words: its name not resolved, or the connect's error, with the Local Network
    /// permission named when a private address (a LAN's, or a tailnet's 100.64/10) refused this process.
    static func connectFailure(errno code: Int32, resolve: Int32, privateFailure: Bool) -> String {
        if resolve != 0 { return "its name didn't resolve (\(String(cString: agent_proxy_resolve_error(resolve))))" }
        let said = String(cString: strerror(code))
        guard privateFailure else { return said }
        // Left unanswered may also be a computer that's away: said as what to check.
        return code == ETIMEDOUT ? "\(said) (if this computer reaches it otherwise, check the \(EgressProxy.localNetworkHint))"
            : "\(said), \(EgressProxy.localNetworkHint)"
    }

    /// A call answered by a server of this process's, waited for on this call's own thread (never a thread of Swift's
    /// pool): its whole HTTP answer. The sessions' token stops here, as it does before an upstream.
    static func answered(_ request: Request, by server: any InProcessMCP) -> Data {
        var headers: [String: String] = [:]
        for header in request.headers where header.name.lowercased() != tokenHeader.lowercased() {
            headers[header.name] = headers[header.name].map { $0 + ", " + header.value } ?? header.value
        }
        let method = request.method, body = request.body
        let answer = Locked<InProcessMCPAnswer?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task {
            let answered = await server.answer(method: method, headers: headers, body: body)
            answer.withLock { $0 = answered }
            done.signal()
        }
        done.wait()
        return (answer.withLock { $0 } ?? InProcessMCPAnswer(status: 500)).serialized
    }

    /// A request to an endpoint that withholds tools, checked.
    enum Checked: Equatable {
        /// Its body as it goes on, and whether it asks for the tools.
        case passed(Data, listsTools: Bool)
        /// The JSON-RPC error to answer with.
        case refused(Data)
    }

    /// A request to an endpoint that withholds tools, failing closed: a POST's body must be a JSON-RPC message or a
    /// batch of them (else -32600), and a `tools/call` must name, as a plain string, a tool not withheld (else
    /// -32601). What passes goes on as read here, written again, so the endpoint reads only what was checked. Another
    /// method (an MCP session's GET or DELETE) passes only with no body.
    static func checked(_ request: Request, withheld: Set<String>) -> Checked {
        let notMessages = error(id: nil, -32600, "Only JSON-RPC messages go to this endpoint.")
        guard request.method == "POST" else { return request.body.isEmpty ? .passed(Data(), listsTools: false) : .refused(notMessages) }
        let parsed = try? JSONSerialization.jsonObject(with: request.body)
        var messages: [[String: Any]] = []
        if let one = parsed as? [String: Any] {
            messages = [one]
        } else if let batch = parsed as? [Any], !batch.isEmpty {
            messages = batch.compactMap { $0 as? [String: Any] }
            if messages.count != batch.count { messages = [] }
        }
        guard !messages.isEmpty, let parsed, let body = try? JSONSerialization.data(withJSONObject: parsed) else { return .refused(notMessages) }
        for message in messages where message["method"] as? String == "tools/call" {
            guard let name = (message["params"] as? [String: Any])?["name"] as? String, !withheld.contains(name) else {
                return .refused(error(id: message["id"], -32601, "This tool is kept from Visor's sessions."))
            }
        }
        let lists = messages.count == 1 && messages[0]["method"] as? String == "tools/list"
        return .passed(body, listsTools: lists)
    }

    /// A JSON-RPC error answering the message `id`.
    static func error(id: Any?, _ code: Int, _ message: String) -> Data {
        let error: [String: Any] = ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
        return (try? JSONSerialization.data(withJSONObject: error)) ?? Data()
    }

    /// An HTTP answer of JSON.
    static func jsonAnswer(_ body: Data) -> Data {
        Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
    }

    /// An endpoint's whole HTTP answer to `tools/list`, without the tools withheld: its body (de-chunked if it came
    /// so) rewritten, as JSON or as an SSE stream's `data:` lines, its length set again. An answer that isn't one of
    /// those (an error, one that can't be read) as it came: a withheld tool's call is refused all the same.
    static func withoutTools(_ withheld: Set<String>, in answer: Data) -> Data {
        let blank = Data("\r\n\r\n".utf8)
        guard let end = answer.range(of: blank) else { return answer }
        let head = String(decoding: answer[..<end.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let headers = lines.dropFirst()
        func header(_ name: String) -> String? {
            headers.first { $0.lowercased().hasPrefix(name + ":") }.map { String($0.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) }
        }
        var body = Data(answer[end.upperBound...])
        if let coding = header("transfer-encoding") {
            guard coding.lowercased() == "chunked", let whole = dechunked(body) else { return answer }
            body = whole
        }
        let type = header("content-type")?.lowercased() ?? ""
        let rewritten: Data?
        if type.hasPrefix("application/json") {
            rewritten = withoutTools(withheld, inMessage: body)
        } else if type.hasPrefix("text/event-stream") {
            // Each event's `data:` line a JSON-RPC message (MCP's streamable HTTP): the listing one rewritten.
            var changed = false
            let events = String(decoding: body, as: UTF8.self).components(separatedBy: "\n").map { line -> String in
                guard line.hasPrefix("data:") else { return line }
                let json = line.dropFirst(5).drop { $0 == " " }
                guard let message = withoutTools(withheld, inMessage: Data(json.utf8)) else { return line }
                changed = true
                return "data: " + String(decoding: message, as: UTF8.self)
            }
            rewritten = changed ? Data(events.joined(separator: "\n").utf8) : nil
        } else {
            rewritten = nil
        }
        guard let rewritten else { return answer }
        var kept = [lines[0]] + headers.filter {
            let name = $0.lowercased()
            return !name.hasPrefix("content-length:") && !name.hasPrefix("transfer-encoding:")
        }
        kept.append("Content-Length: \(rewritten.count)")
        return Data((kept.joined(separator: "\r\n") + "\r\n\r\n").utf8) + rewritten
    }

    /// A `tools/list` result's message without the tools withheld; nil for any other message.
    static func withoutTools(_ withheld: Set<String>, inMessage body: Data) -> Data? {
        guard var message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              var result = message["result"] as? [String: Any], let tools = result["tools"] as? [[String: Any]] else { return nil }
        result["tools"] = tools.filter { ($0["name"] as? String).map(withheld.contains) != true }
        message["result"] = result
        return try? JSONSerialization.data(withJSONObject: message)
    }

    /// A chunked body put together; nil if it isn't whole (cut short, a size that isn't hex).
    static func dechunked(_ body: Data) -> Data? {
        let bytes = [UInt8](body)
        var whole = Data()
        var at = 0
        while true {
            guard let lineEnd = (at..<max(at, bytes.count - 1)).first(where: { bytes[$0] == 13 && bytes[$0 + 1] == 10 }) else { return nil }
            let sizeText = String(decoding: bytes[at..<lineEnd], as: UTF8.self).split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else { return nil }
            at = lineEnd + 2
            if size == 0 { return whole }
            guard at + size + 2 <= bytes.count else { return nil }
            whole.append(contentsOf: bytes[at..<at + size])
            at += size + 2
        }
    }
}

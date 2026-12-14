// Visor's agent-proxy, run (Logan, 19 Nov 2026: Shireworks' agent-proxy is
// Visor's; docs/agent-proxy.md): from ServerSettings' `agentProxy` and the
// server's secrets, the native sessions' MCP pass-through and the relay
// listener (the containers' egress, GitHub gate, DNS and dial-ins). Run two
// ways, the same code:
//
// - on a Mac, as Visor itself, `Visor.app/Contents/MacOS/Visor
//   --agent-proxy`, a launchd job the server keeps (AgentProxyJob): the
//   app's own executable, so it carries the app's signature and reads the
//   server's keychain items as the app does (a bare tool in Contents/Helpers
//   would be another program to the keychain). `run` is that process;
// - on Linux, inside visor-server (`start`, at the server's start).
//
// Moved from Shireworks' v0.15.1 (Sources/AgentProxyHost), without what was
// Shireworks' own: the `shireworks.agent.internal` forward and
// `/mcp/shireworks` (with its agent key), logan-shire-agent's App key (the
// gate attached the auth token Settings keep instead; from 0.71.1 the App's
// key may be kept here, a choice, below), and the relay token handed over on
// standard input (it's the server's secret alone).
//
// Its secrets (ProxySecretStore: the server's `agent-proxy/` items), each
// read again at most once a minute (KeptSecret), so one imported with
// `agent-proxy secret-set` is taken without a restart:
// - `relay-token`, which every relayed stream's PROXY v2 header must carry
//   (TLV 0xE2): made here the first time, kept;
// - `github-app/key`, `github-app/id` and, optional,
//   `github-app/installation`: the GitHub App whose installation tokens the
//   gate attaches, minted here, when its key and id are both kept;
// - `github-token`, the GitHub credential the gate attaches otherwise; none
//   (and no App): what needs one is refused;
// - `claude/oauth-token`, the Claude credential the Anthropic interceptor
//   attaches (Settings › Sessions Container); none: each request to
//   api.anthropic.com is refused, saying where to sign in. From 0.73, more
//   than one, each named (`claude/oauth-token/<name>`, the legacy one
//   `default`), with `claude/accounts` naming them, the active one and
//   whether to fail over (ClaudeAccountsSource); how they stand is written
//   to `agent-proxy/claude-accounts.json` for the server (names alone);
// - `ca.pem` and `ca-key.pem`, the GitHub authority, and `anthropic-ca.pem`
//   and `anthropic-ca-key.pem`, Anthropic's: each made here the first time,
//   its certificate written for the containers to trust;
// - `mcp/token`, the sessions' token (`X-Visor-Proxy`); none: every call
//   refused;
// - `mcp/<upstream>/<header>`, an upstream's secret header.
//
// gh_mcp, answered here at `/mcp/gh` from 0.66 to 0.77, is retired
// (docs/agent-proxy.md): containers reach GitHub through the relay's
// GitHubGate, native sessions with the Mac's own gh.
//
// From 0.72.1, with the pass-through and the relay both run, the relay has
// a dial-in of agent-proxy's own, `mcp.agent.internal:80`, to the
// pass-through's port (DialIn.passThrough): the Sessions container's agents
// reach it there, each with its own token (`agentSession`: where the
// container runs, the server in this same process says whose a token is),
// never `mcp/token`.

import Crypto
import Foundation
import Synchronization
import VisorAgentProxy
import VisorServer
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public enum AgentProxyHost {
    /// Where agent-proxy keeps what isn't secret: `agent-proxy/` in the
    /// server's data folder (its authority's certificate, a gate.json if one
    /// is put there, the settings it last started with), and its egress log.
    public struct Places: Sendable {
        /// The server's data folder: its settings.json is there.
        public var dataDirectory: URL
        /// The egress log's path where the settings name none.
        public var egressLog: String
        public init(dataDirectory: URL, egressLog: String? = nil) {
            self.dataDirectory = dataDirectory
            self.egressLog = egressLog ?? dataDirectory.appendingPathComponent("agent-proxy/egress.log").path
        }

        /// `<data folder>/agent-proxy`.
        public var folder: URL { dataDirectory.appendingPathComponent("agent-proxy", isDirectory: true) }
        /// The server's settings, ServerSettings'.
        public var settingsFile: URL { dataDirectory.appendingPathComponent("settings.json") }
        /// What it last started with, for a settings.json that can't be read.
        public var keptFile: URL { folder.appendingPathComponent("last-good.json") }
        public var caCertificate: String { folder.appendingPathComponent("ca.pem").path }
        /// The Anthropic authority's certificate, beside GitHub's.
        public var anthropicCertificate: String { folder.appendingPathComponent("anthropic-ca.pem").path }
        public var gateRules: String { folder.appendingPathComponent("gate.json").path }
    }

    /// What runs: the relay listener and the MCP pass-through, each where
    /// it's configured and could listen.
    public final class Running: Sendable {
        public let relay: RelayListener?
        public let nativeMCP: NativeMCPProxy?
        /// The pass-through's upstreams as it serves them now: read at each
        /// call, so a change (`updateUpstreams`) is taken by the next call,
        /// and a call in flight finishes on the one it started with. Nil
        /// without a pass-through.
        let upstreams: UpstreamTable?
        /// GitHub's and Anthropic's interceptors, each in place now or made
        /// again until it can be (LateInterceptor); none without a relay.
        let interceptor: LateInterceptor<GitHubInterceptor>?
        let anthropic: LateInterceptor<AnthropicInterceptor>?
        /// Whether each listener configured is listening.
        public let complete: Bool

        init(relay: RelayListener?, nativeMCP: NativeMCPProxy?, upstreams: UpstreamTable? = nil,
             interceptor: LateInterceptor<GitHubInterceptor>?, anthropic: LateInterceptor<AnthropicInterceptor>?, complete: Bool) {
            self.relay = relay
            self.nativeMCP = nativeMCP
            self.upstreams = upstreams
            self.interceptor = interceptor
            self.anthropic = anthropic
            self.complete = complete
        }

        /// The pass-through's upstreams replaced by `given`, live: no
        /// listener restarted, the next call to each going where it says.
        /// False without a pass-through (nothing to change: a restart's).
        @discardableResult
        public func updateUpstreams(_ given: [AgentProxySettings.Upstream], log: @Sendable (String) -> Void) -> Bool {
            guard let upstreams else { return false }
            let endpoints = AgentProxyHost.endpoints(given)
            upstreams.replace(endpoints)
            log("the MCP pass-through's upstreams changed, live: "
                + (endpoints.isEmpty ? "none" : endpoints.map { "/mcp/\($0.name) → \($0.url)" }.joined(separator: ", ")))
            return true
        }

        /// What it serves now (tests, the log).
        public var servedUpstreams: [NativeMCPProxy.Endpoint] { upstreams?.current ?? [] }

        public func stop() {
            relay?.stop()
            nativeMCP?.stop()
            interceptor?.stop { $0.stop() }
            anthropic?.stop { $0.stop() }
        }

        /// Who the Sessions container's agents commit as: the GitHub App's
        /// bot, as its GitHub interceptor finds it (once for the App's
        /// secrets). Nil with no interceptor (no relay), no App, or no
        /// answer from GitHub (said in the log, once).
        public func gitIdentity() async -> ContainerGitIdentity? {
            guard let bot = await interceptor?.current?.gitIdentity() else { return nil }
            return ContainerGitIdentity(name: bot.name, email: bot.email)
        }
    }

    /// agent-proxy started from `settings`: each listener configured, and
    /// what couldn't listen said. Nil when nothing is configured.
    /// `settingsFile` is read again at each dial-in's CONNECT, so a dial-in
    /// added needs no restart. `agentSession`: the session a container
    /// agent's own token acts as, while its agent runs (the server's, where
    /// agent-proxy runs inside the server that runs the container); none:
    /// the pass-through takes the sessions' token alone. `agentTokenCheck`:
    /// whether a token may be one at all, said at once (the server's keys:
    /// VisorServer.passThroughTokenCheck), before `agentSession` is waited
    /// on. `admin`: the owner's GitHub, for the admin container's streams
    /// alone (AdminGitHub: the Mac's shared sign-in); none: they're refused.
    public static func start(_ settings: AgentProxySettings, places: Places, secrets: any SecretStore, version: String,
                             agentSession: (@Sendable (String) async -> String?)? = nil,
                             agentTokenCheck: (@Sendable (String) -> Bool)? = nil,
                             admin: AdminGitHub? = nil,
                             adminMCP: AdminMCPCallers? = nil,
                             log: @escaping @Sendable (String) -> Void) -> Running? {
        guard settings.relayPort != nil || settings.mcp != nil else {
            log("agentProxy has neither `mcp` nor `relayPort`: nothing to serve")
            return nil
        }
        try? FileManager.default.createDirectory(at: places.folder, withIntermediateDirectories: true)
        let store = ProxySecretStore(secrets: secrets)
        var relay: RelayListener?
        var interceptor: LateInterceptor<GitHubInterceptor>?
        var anthropic: LateInterceptor<AnthropicInterceptor>?
        var failed = false
        if let port = settings.relayPort {
            log("the relay listener: its token, GitHub's and Anthropic's interception and its keychain items, then port \(port)")
            (relay, interceptor, anthropic) = startRelay(settings, port: port, places: places, secrets: secrets, store: store, admin: admin, log: log)
            failed = relay == nil
        }
        var nativeMCP: NativeMCPProxy?
        var upstreams: UpstreamTable?
        if let mcp = settings.mcp {
            log("the MCP pass-through")
            let table = UpstreamTable(endpoints(mcp.upstreams))
            nativeMCP = startMCP(mcp, table: table, secrets: secrets, agentSession: agentSession, agentTokenCheck: agentTokenCheck,
                                 adminMCP: adminMCP, log: log)
            upstreams = nativeMCP == nil ? nil : table
            failed = failed || nativeMCP == nil
        }
        let serving = [relay == nil ? nil : "the relay listener", nativeMCP == nil ? nil : "the MCP pass-through"].compactMap { $0 }
        log((version.isEmpty ? "" : "\(version), ") + "pid \(getpid()): agent-proxy serves " + (serving.isEmpty ? "nothing" : serving.joined(separator: " and "))
            + (failed ? ", not all it was asked for" : ""))
        return Running(relay: relay, nativeMCP: nativeMCP, upstreams: upstreams, interceptor: interceptor, anthropic: anthropic,
                       complete: !failed)
    }

    /// The relay listener, its egress proxy, GitHub's and Anthropic's
    /// interception and DNS.
    private static func startRelay(_ settings: AgentProxySettings, port: Int, places: Places, secrets: any SecretStore,
                                   store: ProxySecretStore, admin: AdminGitHub?, log: @escaping @Sendable (String) -> Void)
        -> (RelayListener?, LateInterceptor<GitHubInterceptor>?, LateInterceptor<AnthropicInterceptor>?) {
        let maxConnections = settings.maxConnections ?? RelayListener.defaultMaxConnections
        let maxConnectionsPerLease = settings.maxConnectionsPerLease ?? RelayListener.defaultMaxConnectionsPerLease
        if let problem = RelayListener.capsProblem(maxConnections: maxConnections, maxConnectionsPerLease: maxConnectionsPerLease) {
            log("agentProxy: \(problem): no relay listener")
            return (nil, nil, nil)
        }
        // Made first, then read: a KeptSecret keeps what it read for a
        // minute, so one asked before the token was made would refuse every
        // relayed stream for that minute (a container booted within it had
        // no egress).
        // One for each container's lease (the Sessions container's and the
        // admin container's), so a stream proves which it is: a lease's
        // token admits that lease alone (RelayListener).
        var relayTokens: [String: KeptSecret] = [:]
        for lease in AgentProxySettings.relayLeases {
            let name = AgentProxySettings.relayTokenName(lease: lease)
            if case .absent = secrets.lookup(AgentProxySettings.secretKey(name)) {
                secrets.set(AgentProxySettings.secretKey(name), SecretToken.mint())
                log("the relay's token for container:\(lease) made (agent-proxy/\(name))")
            }
            relayTokens[lease] = KeptSecret(name, in: secrets)
        }
        let egressPath = settings.egressLog ?? places.egressLog
        try? FileManager.default.createDirectory(atPath: (egressPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let egress = EgressLog(file: URL(fileURLWithPath: egressPath))
        let policy = EgressPolicy(allow: settings.egressAllow)
        for entry in policy.rejected { log("egressAllow's \(entry) passed over: not a CIDR, an address, a host:port or a host:port@CIDR") }
        if !policy.ranges.isEmpty || !policy.destinations.isEmpty {
            log("egressAllow lists this computer's networks: on macOS that needs Visor's Local Network permission (\(EgressProxy.localNetworkHint))")
        }
        let githubToken = KeptSecret(AgentProxySettings.githubTokenName, in: secrets)
        let appKey = KeptSecret(AgentProxySettings.githubAppKeyName, in: secrets)
        let appID = KeptSecret(AgentProxySettings.githubAppIDName, in: secrets)
        let appInstallation = KeptSecret(AgentProxySettings.githubAppInstallationName, in: secrets)
        let app: @Sendable () -> GitHubAppSecrets? = {
            GitHubAppSecrets(key: appKey.value, id: appID.value, installation: appInstallation.value)
        }
        let gateRules = settings.gateRules ?? (FileManager.default.fileExists(atPath: places.gateRules) ? places.gateRules : nil)
        let gitHubCertificate = settings.caCertificate ?? places.caCertificate
        let makeGitHub: @Sendable (@escaping @Sendable (String) -> Void) -> GitHubInterceptor? = { said in
            GitHubInterceptor.make(secrets: store, caCertificate: gitHubCertificate, gateRules: gateRules, token: { githubToken.value },
                                   app: app, egress: egress, admin: admin, log: said)
        }
        log("reading the Claude accounts")
        let claude = ClaudeAccountsSource(secrets: secrets).pool(report: ClaudeAccountsReport.file(in: places.dataDirectory), log: log)
        let anthropicCertificate = places.anthropicCertificate
        let makeAnthropic: @Sendable (@escaping @Sendable (String) -> Void) -> AnthropicInterceptor? = { said in
            AnthropicInterceptor.make(secrets: store, caCertificate: anthropicCertificate, pool: claude, egress: egress, log: said)
        }
        // Each in place now, or made again every 30 s until it can be (its
        // authority unreadable: a locked keychain), with no restart; GitHub's
        // hosts refused meanwhile, never plain egress (LateInterceptor).
        let interceptor = LateInterceptor<GitHubInterceptor>(name: "github", guarded: Set(GitHubHosts.all), log: log)
        let anthropic = LateInterceptor<AnthropicInterceptor>(name: "anthropic", log: log)
        if let made = makeGitHub(log) {
            interceptor.install(made)
        } else {
            log("github: GitHub's hosts are refused, not plain egress, until its interceptor can be made (tried again every 30 s)")
            // Quietly: each try that fails would say the same; one that
            // works is said (LateInterceptor).
            interceptor.retry(every: Self.interceptorRetry) { makeGitHub({ _ in }) }
        }
        if let made = makeAnthropic(log) {
            anthropic.install(made)
        } else {
            anthropic.retry(every: Self.interceptorRetry) { makeAnthropic({ _ in }) }
        }
        let proxy = EgressProxy(policy: policy, interceptor: Interceptors([interceptor, anthropic]), egress: egress, log: log)
        var dns = DNSSettings(hosts: [])
        if let split = settings.dns {
            if let suffixes = split.tailnetSuffixes { dns.tailnetSuffixes = suffixes }
            if let tailnet = split.tailnet { dns.tailnet = tailnet }
            if let fallbacks = split.fallbacks { dns.fallbacks = fallbacks }
        }
        let resolver = DNSForwarder(routes: { [dns] in dns.routes() }, exchange: NIODNSExchange(), log: log)
        let initial = dialIns(settings, log: log)
        // The pass-through's own, as it was started (a port changed takes a restart, as the pass-through's does).
        let own = passThroughDialIn(settings).map { [$0] } ?? []
        let settingsFile = places.settingsFile
        let leaseTokens = relayTokens
        guard let relay = RelayListener(port: port, relayTokens: { leaseTokens[$0]?.value }, proxy: proxy, dns: resolver,
                                        dialIns: { ((try? configured(at: settingsFile)).flatMap { $0 }.map { Self.dialIns($0, log: nil) } ?? initial) + own },
                                        maxConnections: maxConnections, maxConnectionsPerLease: maxConnectionsPerLease, log: log) else {
            log("loopback port \(port) can't be had for the relay listener (another listener on it?)")
            interceptor.stop { $0.stop() }
            anthropic.stop { $0.stop() }
            return (nil, nil, nil)
        }
        relay.start()
        let listed = policy.ranges + policy.destinations.sorted().map { destination in
            policy.pins[destination].map { "\(destination)@\($0.joined(separator: "+"))" } ?? destination
        }
        log("the relay listener is on loopback port \(port), answering DNS, logging egress to \(egressPath)"
            + (listed.isEmpty ? ", egress to the internet alone" : ", egress to the internet and \(listed.joined(separator: ", "))")
            + (initial + own).map { ", \($0.host):\($0.port) to loopback port \($0.hostPort)" }.joined()
            + (githubToken.isSet || app() != nil ? ""
                : "; no auth token for GitHub (agent-proxy secret-set github-token, or github-app/key and github-app/id): what needs one is refused"))
        return (relay, interceptor, anthropic)
    }

    /// How often an interceptor that couldn't be made is made again.
    static let interceptorRetry: Duration = .seconds(30)

    /// The native sessions' MCP pass-through. An upstream named gh (gh_mcp,
    /// retired) is passed over.
    private static func startMCP(_ mcp: AgentProxySettings.MCP, table: UpstreamTable, secrets: any SecretStore,
                                 agentSession: (@Sendable (String) async -> String?)?,
                                 agentTokenCheck: (@Sendable (String) -> Bool)?,
                                 adminMCP: AdminMCPCallers? = nil,
                                 log: @escaping @Sendable (String) -> Void) -> NativeMCPProxy? {
        guard (1...65535).contains(mcp.port) else {
            log("agentProxy.mcp's port \(mcp.port) isn't a port: no MCP pass-through")
            return nil
        }
        if mcp.upstreams.contains(where: { $0.name == "gh" }) {
            log("agentProxy.mcp's upstream gh passed over: gh_mcp is retired (GitHub through the relay, or the Mac's own gh)")
        }
        let upstreams = table.current
        let token = KeptSecret(AgentProxySettings.mcpTokenName, in: secrets)
        // The admin container's Nimbus key, read here (a minute at most), never the guest's.
        let adminKey = KeptSecret(AgentProxySettings.adminNimbusKeyName, in: secrets)
        let admin = adminMCP.map { callers in
            AdminMCP(isAdmin: callers.isAdmin, key: { adminKey.value }, called: callers.called)
        }
        guard let proxy = NativeMCPProxy(port: UInt16(mcp.port), endpoints: { table.current }, admits: { token.admits($0) },
                                         secret: { upstream, header in
                                             secrets.get(AgentProxySettings.secretKey(AgentProxySettings.mcpSecretName(upstream: upstream,
                                                                                                                       header: header)))
                                         }, agentSession: agentSession,
                                         agentTokenCheck: agentTokenCheck, admin: admin, log: log) else {
            log("loopback port \(mcp.port) can't be had for the MCP pass-through (another listener on it?)")
            return nil
        }
        proxy.start()
        let served = upstreams.map { "/mcp/\($0.name)" }
        log("the MCP pass-through is on loopback port \(mcp.port): "
            + (served.isEmpty ? "no upstreams" : served.joined(separator: ", "))
            + (token.isSet ? "" : "; no sessions' token yet (agent-proxy secret-set mcp/token): every native session's call refused")
            + (agentSession == nil ? "" : "; the Sessions container's agents each with a token of its own")
            + (admin == nil ? "" : adminKey.isSet ? "; the admin container's with the Nimbus admin key" : "; no Nimbus admin key yet (agent-proxy secret-set admin/nimbus/authorization)"))
        return proxy
    }

    /// The settings' dial-ins, each name a DNS label and each port one; any
    /// other passed over (said in the log, at the start), and so is one named
    /// as the pass-through's own (`mcp`).
    static func dialIns(_ settings: AgentProxySettings, log: (@Sendable (String) -> Void)?) -> [DialIn] {
        settings.dialIns.compactMap { given in
            guard DialIn.isName(given.name), (1...65535).contains(given.port), (1...65535).contains(given.hostPort) else {
                log?("dial-in \(given.name):\(given.port) passed over: a name of lower-case letters, digits and hyphens, and ports from 1 to 65535")
                return nil
            }
            guard given.name != DialIn.passThroughName else {
                log?("dial-in \(given.name):\(given.port) passed over: \(given.name).\(DialIn.domain) is the MCP pass-through's own")
                return nil
            }
            if let address = given.address, !DialIn.isAddress(address) {
                log?("dial-in \(given.name):\(given.port) passed over: its address, \(address), isn't a host name or an IPv4 address")
                return nil
            }
            return DialIn(name: given.name, port: given.port, hostPort: given.hostPort, address: given.address)
        }
    }

    /// The pass-through's own dial-in (`mcp.agent.internal:80`, to its
    /// loopback port), where `settings` run the pass-through on a port; nil
    /// otherwise. Only beside the relay listener: it's the relay's.
    static func passThroughDialIn(_ settings: AgentProxySettings) -> DialIn? {
        guard let port = settings.mcp?.port else { return nil }
        guard (1...65535).contains(port) else { return nil }
        return DialIn.passThrough(to: port)
    }

    // MARK: The settings, as agent-proxy reads them

    /// The file can't be read as settings.
    struct Unreadable: Error, CustomStringConvertible {
        let description: String
    }

    /// settings.json's `agentProxy`: nil when the file or its `agentProxy`
    /// isn't there; throws when the file is there and it can't be read
    /// (not JSON, or an `agentProxy` that isn't one).
    static func configured(at file: URL) throws -> AgentProxySettings? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data: Data
        do { data = try Data(contentsOf: file) } catch { throw Unreadable(description: "\(file.path) can't be read: \(error)") }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Unreadable(description: "\(file.path) isn't a JSON object")
        }
        guard let given = object["agentProxy"], !(given is NSNull) else { return nil }
        do {
            return try JSONDecoder().decode(AgentProxySettings.self, from: JSONSerialization.data(withJSONObject: given))
        } catch {
            throw Unreadable(description: "\(file.path)'s agentProxy can't be read: \(error)")
        }
    }

    /// Whether settings.json has an `agentProxy`; nil when it can't be read
    /// (nothing is stopped on what isn't known).
    public static func isConfigured(_ places: Places) -> Bool? {
        do { return try configured(at: places.settingsFile) != nil } catch { return nil }
    }

    /// What agent-proxy starts with: settings.json's `agentProxy`, kept as
    /// the last good (0600); or, when settings.json is there and can't be
    /// read (a typo), the last good, so a restart while it's broken doesn't
    /// leave every container's egress down (`kept` true). Nil: no
    /// `agentProxy`, and nothing kept to stand in.
    public static func loadKeeping(_ places: Places) -> (settings: AgentProxySettings, kept: Bool)? {
        do {
            guard let settings = try configured(at: places.settingsFile) else { return nil }
            if let data = try? JSONEncoder().encode(settings) {
                try? FileManager.default.createDirectory(at: places.folder, withIntermediateDirectories: true)
                if (try? data.write(to: places.keptFile, options: .atomic)) != nil {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: places.keptFile.path)
                }
            }
            return (settings, false)
        } catch {
            guard let data = try? Data(contentsOf: places.keptFile),
                  let kept = try? JSONDecoder().decode(AgentProxySettings.self, from: data) else { return nil }
            return (kept, true)
        }
    }

    /// The pass-through's endpoints for the settings' upstreams: gh (gh_mcp,
    /// retired) passed over.
    static func endpoints(_ upstreams: [AgentProxySettings.Upstream]) -> [NativeMCPProxy.Endpoint] {
        upstreams.filter { $0.name != "gh" }.map { given in
            NativeMCPProxy.Endpoint(name: given.name, url: given.url, headers: given.headers, secretHeaders: given.secretHeaders,
                                    withheldTools: given.withheldTools, containerHost: given.containerHost)
        }
    }

    /// Whether `old` and `new` differ in their MCP upstreams alone (the
    /// pass-through there in both): a change the running proxy takes live
    /// (Running.updateUpstreams), with no restart. Anything else (a port, the
    /// relay, egress, dial-ins, the pass-through added or taken away) is a
    /// restart's.
    public static func differInUpstreamsAlone(_ old: AgentProxySettings?, _ new: AgentProxySettings?) -> Bool {
        guard var old, var new, old != new, old.mcp != nil, new.mcp != nil else { return false }
        old.mcp?.upstreams = []
        new.mcp?.upstreams = []
        return old == new
    }

    /// A digest of `settings`, as the launchd job's plist carries it: a job
    /// of other settings is started again (AgentProxyJob).
    public static func digest(_ settings: AgentProxySettings?) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(settings)) ?? Data()
        return SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

/// The pass-through's upstreams, read at each call and replaced whole.
final class UpstreamTable: Sendable {
    private let endpoints: Mutex<[NativeMCPProxy.Endpoint]>

    init(_ endpoints: [NativeMCPProxy.Endpoint]) { self.endpoints = Mutex(endpoints) }

    var current: [NativeMCPProxy.Endpoint] { endpoints.withLock { $0 } }

    func replace(_ given: [NativeMCPProxy.Endpoint]) { endpoints.withLock { $0 = given } }
}

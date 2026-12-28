// agent-proxy's side for Anthropic's API (docs/containers.md, "Claude's
// sign-in"): a container's CONNECT to api.anthropic.com on port 443 is
// opened here with a leaf of agent-proxy's Anthropic authority
// (AgentProxyCA.Scope.anthropic, constrained to that one name), and each
// request in it goes on as it came, with the bearer of the container's own
// sign-in (`/login` in a session there), which is the container's to make,
// refresh and spend. agent-proxy keeps no Claude credential and adds none
// (0.72 to 0.107 it did). A request without one of its own is answered 401
// in Anthropic's own error form, saying to send /login. Each request is a
// line of the egress log (route `anthropic`): its method, its path's class
// and whether it went on; never a body, a header or a credential.

import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL

/// Anthropic's API, opened: each request sent on with its own credential.
public final class AnthropicInterceptor: GitHubIntercepting, Sendable {
    /// The one host it opens.
    public static let host = "api.anthropic.com"
    /// What a request without a credential of its own is told.
    public static let notSignedIn = "This container isn't signed in to Claude. Send /login in this session to sign in."

    /// How Anthropic is reached: its host, with the system's trust; in a
    /// test, a stand-in's address and authority.
    struct Upstream: Sendable {
        var address: @Sendable (String) -> (host: String, port: Int)
        var tls: TLSConfiguration

        static let anthropic = Upstream(address: { ($0, 443) }, tls: .makeClientConfiguration())
    }

    /// How long a client's connection may be quiet between requests before
    /// it's closed. Claude Code keeps a pool of them open; each holds one of
    /// its container's places at the relay (ConnectionCaps).
    static let defaultIdleTimeout = TimeAmount.seconds(60)

    let upstream: Upstream
    let log: @Sendable (String) -> Void
    /// Where each request is logged (none: the lines of `log` alone).
    let egress: EgressLog?
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
    let upstreamContext: NIOSSLContext
    let idleTimeout: TimeAmount
    private let ca: AgentProxyCA
    /// The host's TLS context, with its leaf, and when it was made: a leaf is
    /// good for a week and made again after a day.
    private let leafContext = Locked<(context: NIOSSLContext, made: Date)?>(nil)

    init(ca: AgentProxyCA, upstream: Upstream = .anthropic, egress: EgressLog? = nil,
         idleTimeout: TimeAmount = AnthropicInterceptor.defaultIdleTimeout, log: @escaping @Sendable (String) -> Void) throws {
        self.ca = ca
        self.upstream = upstream
        self.egress = egress
        self.idleTimeout = idleTimeout
        self.log = log
        upstreamContext = try NIOSSLContext(configuration: upstream.tls)
    }

    /// The interceptor, or nil (the reason logged): its authority, kept in
    /// `secrets` and made the first time, its certificate written to
    /// `caCertificate` (mode 644) for the containers to trust. Without the
    /// authority there is none, and api.anthropic.com is a plain tunnel.
    public static func make(secrets: any AgentProxySecrets, caCertificate: String, egress: EgressLog?,
                            log: @escaping @Sendable (String) -> Void) -> AnthropicInterceptor? {
        let ca: AgentProxyCA
        do {
            ca = try AgentProxyCA.kept(in: secrets, scope: .anthropic)
        } catch {
            log("anthropic: its authority couldn't be read or made (\(error)): api.anthropic.com is plain egress")
            return nil
        }
        do {
            try ca.writeCertificate(to: caCertificate)
        } catch {
            log("anthropic: its authority's certificate couldn't be written to \(caCertificate): \(error)")
        }
        do {
            let interceptor = try AnthropicInterceptor(ca: ca, egress: egress, log: log)
            log("anthropic: api.anthropic.com is opened with the authority in \(caCertificate); each request goes with its own sign-in")
            return interceptor
        } catch {
            log("anthropic: no TLS for api.anthropic.com (\(error)): it is plain egress")
            return nil
        }
    }

    public func stop() {
        group.shutdownGracefully { _ in }
    }

    /// api.anthropic.com, on port 443.
    public func intercepts(_ destination: EgressProxy.Destination) -> Bool {
        destination.port == 443 && destination.host.lowercased() == Self.host
    }

    /// A tunnel's client, its CONNECT answered: TLS as the host, then its
    /// requests, each sent on as it came. Returns once the client's
    /// stream has closed.
    public func adopt(_ client: Int32, host: String, caller: EgressProxy.Caller) {
        let context: NIOSSLContext
        do {
            context = try serverContext()
        } catch {
            log("\(caller.session) \(host): no leaf could be made: \(error)")
            close(client)
            return
        }
        let interceptor = self
        let channel: Channel
        do {
            channel = try ClientBootstrap(group: group)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        let operations = channel.pipeline.syncOperations
                        try operations.addHandler(NIOSSLServerHandler(context: context))
                        try operations.configureHTTPServerPipeline(withErrorHandling: true)
                        try operations.addHandler(RequestHandler(interceptor: interceptor, caller: caller))
                    }
                }
                .withConnectedSocket(client)
                .wait()
        } catch {
            log("\(caller.session) \(host): the tunnel wasn't taken: \(error)")
            return
        }
        try? channel.closeFuture.wait()
    }

    private func serverContext() throws -> NIOSSLContext {
        if let held = leafContext.withLock({ $0 }), Date().timeIntervalSince(held.made) < 24 * 3600 { return held.context }
        let (leaf, key) = try ca.leaf(for: Self.host)
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(try NIOSSLCertificate(bytes: Array(try leaf.serializeAsPEM().pemString.utf8), format: .pem)),
                               .certificate(try NIOSSLCertificate(bytes: Array(try ca.pem.utf8), format: .pem))],
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(key.pemRepresentation.utf8), format: .pem)))
        configuration.applicationProtocols = ["http/1.1"]
        let made = try NIOSSLContext(configuration: configuration)
        leafContext.withLock { $0 = (made, Date()) }
        return made
    }

    /// The placeholder agents in a container had for a credential until
    /// 0.108: none of their own.
    static let placeholder = "visor-agent-proxy"

    /// Whether a request brings a credential of its own: an `Authorization`
    /// bearer that isn't the placeholder (as a container's own sign-in
    /// sends). The placeholder, or an `x-api-key` alone or beside it, is none.
    static func ownCredential(_ given: HTTPHeaders) -> Bool {
        given["authorization"].contains { value in
            let words = value.split(separator: " ", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return words.count == 2 && words[0].lowercased() == "bearer" && !words[1].isEmpty && words[1] != placeholder
        }
    }

    /// A request's headers as they go on: as they came, only the
    /// proxy's headers taken off, and the host set.
    static func passedOn(_ given: HTTPHeaders) -> HTTPHeaders {
        var headers = given
        for name in ["proxy-authorization", "proxy-connection"] { headers.remove(name: name) }
        headers.replaceOrAdd(name: "host", value: host)
        return headers
    }

    /// The answer to a request without a credential: 401, in Anthropic's
    /// error form (`{"type":"error","error":{"type":"authentication_error",…}}`),
    /// which Claude Code shows as it shows Anthropic's own.
    static func refusal() -> (HTTPResponseHead, [UInt8]) {
        let object: [String: Any] = ["type": "error", "error": ["type": "authentication_error", "message": notSignedIn]]
        let bytes = Array((try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data())
        var headers = HTTPHeaders()
        headers.add(name: "content-type", value: "application/json")
        headers.add(name: "content-length", value: "\(bytes.count)")
        return (HTTPResponseHead(version: .http1_1, status: .unauthorized, headers: headers), bytes)
    }

    /// One request, as it went, in the egress log: no body, header or token.
    func record(_ caller: EgressProxy.Caller, method: String, uri: String, _ outcome: EgressLog.Outcome) {
        egress?.record(EgressLog.Entry(host: Self.host, port: 443, lease: caller.lease, agentClaimed: caller.agent, route: .anthropic,
                                       outcome: outcome, method: method, pathClass: GitHubGate.pathClass(uri),
                                       decision: outcome == .refused ? "refuse" : "allow"))
    }
}

// agent-proxy's way to OpenRouter (docs/containers.md, "OpenRouter's key"):
// a container's CONNECT to `openrouter.agent.internal:80`, a name of
// agent-proxy's own, is answered here in plain HTTP (no authority to trust:
// the stream never leaves this computer), and each request in it goes on to
// openrouter.ai over TLS with the key kept on this computer in place of
// whatever credential the agent sent (a placeholder).
//
// Only for the one lease it's made for (the Sessions container's, proven by
// the relay's token: RelayListener), and only for `requests`: the exact
// methods and paths a harness needs to run a model. Matched as they came,
// not tidied first, so a `..`, an encoded or a doubled slash is just
// another path, and refused. Nothing that lists, makes or changes a key.
//
// The answer goes back as it streams. The key is masked in its headers and
// in an error's body; a model's words aren't searched for it. Four answers
// are read whole first (`held`): 401 (the key turned down), 402 (no credit)
// and 403 (a spending limit reached, or another refusal), said in words for
// the session, and the key's own status, passed on without the account's
// ids. A redirect isn't followed. Each request is
// a line of the egress log (route `openrouter`): never a body, a header or
// the key.

import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL

/// The key as it's kept, and what OpenRouter makes of it.
public struct OpenRouterCredential: Sendable {
    /// Why no request can go on, in words for the session. `later`: it may
    /// be asked again soon (the keychain didn't answer).
    public struct Unavailable: Error, Equatable, CustomStringConvertible {
        public let description: String
        public let later: Bool

        public init(_ description: String, later: Bool = false) {
            self.description = description
            self.later = later
        }
    }

    /// The key for a request now. Asked at each, with whether its answer
    /// will show that the key is good.
    let key: @Sendable (_ showsKey: Bool) -> Result<String, Unavailable>
    /// OpenRouter's answer to a request made with `key`: turned down, or
    /// taken.
    let answered: @Sendable (_ key: String, _ taken: Bool) -> Void

    public init(key: @escaping @Sendable (Bool) -> Result<String, Unavailable>, answered: @escaping @Sendable (String, Bool) -> Void) {
        self.key = key
        self.answered = answered
    }
}

/// OpenRouter's API for one container, with this computer's key.
public final class OpenRouterGateway: Sendable {
    /// The name containers dial, `openrouter.agent.internal`, and its port.
    public static let name = "openrouter"
    public static let port = 80
    /// The one host it goes on to.
    static let host = "openrouter.ai"
    /// The key's own status.
    static let keyStatus = "/api/v1/key"

    /// What may be asked: the method and the path, and whether an answer to
    /// it shows the key is good (a list anyone may read doesn't).
    static let requests: [String: Bool] = [
        "GET " + keyStatus: true,
        "GET /api/v1/models": false,
        "GET /api/v1/models/user": true,
        "GET /api/v1/ori/launch-settings": false,
        "POST /api/v1/messages": true,
        "POST /api/v1/messages/count_tokens": false,
        "POST /api/v1/responses": true,
    ]

    /// How OpenRouter is reached: its host, with the system's trust; in a
    /// test, a stand-in's address and authority.
    struct Upstream: Sendable {
        var address: (host: String, port: Int)
        var tls: TLSConfiguration

        static let openRouter = Upstream(address: (OpenRouterGateway.host, 443), tls: .makeClientConfiguration())
    }

    /// The one lease it answers.
    let lease: String
    let credential: OpenRouterCredential
    let upstream: Upstream
    let upstreamContext: NIOSSLContext
    let egress: EgressLog?
    let log: @Sendable (String) -> Void
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)

    init(lease: String, credential: OpenRouterCredential, upstream: Upstream, egress: EgressLog?, log: @escaping @Sendable (String) -> Void) throws {
        self.lease = lease
        self.credential = credential
        self.upstream = upstream
        self.egress = egress
        self.log = log
        upstreamContext = try NIOSSLContext(configuration: upstream.tls)
    }

    /// For `lease` alone, with `credential`; nil (said in the log) where
    /// there's no TLS to be had.
    public static func make(lease: String, credential: OpenRouterCredential, egress: EgressLog?,
                            log: @escaping @Sendable (String) -> Void) -> OpenRouterGateway? {
        do {
            return try OpenRouterGateway(lease: lease, credential: credential, upstream: .openRouter, egress: egress, log: log)
        } catch {
            log("openrouter: no TLS for \(host) (\(error)): \(name).\(DialIn.domain) isn't answered")
            return nil
        }
    }

    public func stop() {
        group.shutdownGracefully { _ in }
    }

    /// Whether this CONNECT is its own.
    static func takes(_ destination: EgressProxy.Destination) -> Bool {
        DialIn.names(name, destination.host) && Int(destination.port) == port
    }

    /// A stream's client, its CONNECT answered: its requests, each sent on
    /// with the key. Returns once the stream has closed.
    func adopt(_ client: Int32, caller: EgressProxy.Caller) {
        let gateway = self
        let channel: Channel
        do {
            channel = try ClientBootstrap(group: group)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        let operations = channel.pipeline.syncOperations
                        try operations.configureHTTPServerPipeline(withErrorHandling: true)
                        try operations.addHandler(RequestHandler(gateway: gateway, caller: caller))
                    }
                }
                .withConnectedSocket(client)
                .wait()
        } catch {
            log("\(caller.session) openrouter: the stream wasn't taken: \(error)")
            return
        }
        try? channel.closeFuture.wait()
    }

    /// Where a request may go: its line of `requests`; nil: nowhere. Its
    /// path as it came, up to its query.
    static func allowed(_ head: HTTPRequestHead) -> (path: String, showsKey: Bool)? {
        let path = path(of: head.uri)
        return requests["\(head.method.rawValue) \(path)"].map { (path, $0) }
    }

    static func path(of uri: String) -> String { String(uri.prefix { $0 != "?" }) }

    /// What an agent sent that isn't OpenRouter's to see: its credentials,
    /// and what a proxy adds.
    private static let dropped: Set<String> = ["authorization", "x-api-key", "cookie", "forwarded", "via", "connection", "keep-alive",
                                               "upgrade", "te"]

    /// A request's headers as they go on, with `key` alone as credential.
    static func outgoing(_ given: HTTPHeaders, key: String) -> HTTPHeaders {
        var headers = HTTPHeaders(given.filter { header in
            let name = header.name.lowercased()
            return !dropped.contains(name) && !name.hasPrefix("proxy-") && !name.hasPrefix("x-forwarded-")
        })
        headers.replaceOrAdd(name: "host", value: host)
        // Its answer as plain bytes, so the key in an error can be masked.
        headers.replaceOrAdd(name: "accept-encoding", value: "identity")
        headers.add(name: "authorization", value: "Bearer " + key)
        return headers
    }

    /// An answer's headers as they go back: the key masked, no cookie set.
    static func returned(_ given: HTTPHeaders, key: String) -> HTTPHeaders {
        var headers = GitHubInterceptor.scrubbed(given, key)
        for name in ["set-cookie", "connection", "keep-alive"] { headers.remove(name: name) }
        return headers
    }

    /// An answer of the gateway's own, as both OpenRouter's API and
    /// Anthropic's form say an error, so each harness shows its words.
    static func said(_ status: HTTPResponseStatus, _ message: String) -> (HTTPResponseHead, [UInt8]) {
        let type = switch status {
        case .unauthorized: "authentication_error"
        case .paymentRequired: "billing_error"
        case .forbidden: "permission_error"
        default: "api_error"
        }
        return json(status, ["type": "error", "error": ["type": type, "message": message, "code": Int(status.code)] as [String: Any]])
    }

    static func json(_ status: HTTPResponseStatus, _ object: [String: Any]) -> (HTTPResponseHead, [UInt8]) {
        let bytes = Array((try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data())
        var headers = HTTPHeaders()
        headers.add(name: "content-type", value: "application/json")
        headers.add(name: "content-length", value: "\(bytes.count)")
        return (HTTPResponseHead(version: .http1_1, status: status, headers: headers), bytes)
    }

    /// What the session is told when OpenRouter turns the key down.
    public static let turnedDown = "OpenRouter turns down the key kept in Visor: paste a new one in Visor's Settings › Sessions Container on the Mac."

    /// Whether an answer is read whole before it goes back.
    static func isHeld(_ status: HTTPResponseStatus, path: String) -> Bool {
        [.unauthorized, .paymentRequired, .forbidden].contains(status) || (status == .ok && path == keyStatus)
    }

    /// A held answer as it goes back.
    static func held(_ head: HTTPResponseHead, body: [UInt8], key: String) -> (HTTPResponseHead, [UInt8]) {
        let status = head.status
        let given = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any]
        switch status {
        case .unauthorized:
            return said(status, turnedDown)
        case .paymentRequired, .forbidden:
            guard let words = spent(status, given?["error"] as? [String: Any], key: key) else {
                // Refused for something else: OpenRouter's own answer.
                var scrubber = GitHubInterceptor.Scrubber(token: key)
                let bytes = scrubber.pass(body) + scrubber.finish()
                var passed = HTTPResponseHead(version: .http1_1, status: status, headers: returned(head.headers, key: key))
                passed.headers.remove(name: "transfer-encoding")
                passed.headers.replaceOrAdd(name: "content-length", value: "\(bytes.count)")
                return (passed, bytes)
            }
            var answer = said(status, words)
            if let wait = head.headers.first(name: "retry-after") { answer.0.headers.add(name: "retry-after", value: wait) }
            return answer
        default:
            // The key's status: what it has left, not whose it is.
            guard let data = given?["data"] as? [String: Any] else { return said(.badGateway, "OpenRouter's answer about the key couldn't be read.") }
            let shown = data.filter { ["label", "limit", "limit_remaining", "limit_reset", "is_free_tier", "expires_at"].contains($0.key) || $0.key.hasPrefix("usage") }
            return json(status, ["data": shown])
        }
    }

    /// What the session is told when no more may be spent, by the
    /// `limit_source` OpenRouter gives with it; nil: it's a 403 for another
    /// reason. A key's own limit, once spent, is a 403, not a 402.
    private static func spent(_ status: HTTPResponseStatus, _ error: [String: Any]?, key: String) -> String? {
        let source = (error?["metadata"] as? [String: Any])?["limit_source"] as? String
        let message = (error?["message"] as? String)?.replacingOccurrences(of: key, with: "***") ?? ""
        let words: String
        switch source {
        case "openrouter_key_limit":
            words = "The OpenRouter key kept in Visor has reached its spending limit: raise it at OpenRouter, or wait until it begins again."
        case "openrouter_in_flight_budget":
            words = "OpenRouter has too much running for this account's credit: wait a little, then try again."
        case .some(let other) where other.hasSuffix("_budget"):
            words = "A spending limit on the OpenRouter account is reached: raise it there, or wait until it begins again."
        case _ where status == .paymentRequired:
            words = "OpenRouter has no credit left for this request: add credit there, or raise the key's limit."
        case _ where message.lowercased().contains("limit exceeded"):
            words = "A spending limit at OpenRouter is reached: raise it there, or wait until it begins again."
        default:
            return nil
        }
        return words + (message.isEmpty ? "" : " It said: \(message.prefix(500))")
    }

    /// One request, as it went, in the egress log.
    func record(_ caller: EgressProxy.Caller, _ head: HTTPRequestHead, _ outcome: EgressLog.Outcome) {
        egress?.record(EgressLog.Entry(host: Self.host, port: 443, lease: caller.lease, agentClaimed: caller.agent, route: .openRouter,
                                       outcome: outcome, method: head.method.rawValue, pathClass: GitHubGate.pathClass(head.uri),
                                       decision: outcome == .refused ? "refuse" : "allow"))
    }
}

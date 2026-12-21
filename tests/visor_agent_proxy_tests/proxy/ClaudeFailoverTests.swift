// Several Claude accounts through agent-proxy end to end (docs/containers.md,
// "Claude's credential"): a container's request through the relay listener
// to a stand-in for Anthropic that refuses one account at its limit (a 429
// with the unified rate-limit headers, then the connection closed, as a
// refusal may) and answers the other. The refused request goes on once with
// the next account, whole; the first is passed over until its reset, then
// used again; a 429 that isn't a limit's, or failover turned off, goes back
// as it came, sent once. No token is ever answered or logged. The tokens are
// made-up strings.

import CAgentProxyPOSIX
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
@testable import VisorAgentProxy
import XCTest

/// Anthropic played over TLS: each request's token (as its name) and body
/// length kept, and answered as `answer` says for that name.
private final class LimitedAnthropic: Sendable {
    struct Answer: Sendable {
        var status: HTTPResponseStatus
        var headers: [(String, String)]
        var body: String
        var close: Bool
    }

    let port: Int
    let heard = Locked<[(name: String, body: Int)]>([])
    private let channel: Channel

    init(ca: AgentProxyCA, group: EventLoopGroup, names: [String: String], answer: @escaping @Sendable (String) -> Answer) throws {
        let (leaf, key) = try ca.leaf(for: AnthropicInterceptor.host)
        let context = try NIOSSLContext(configuration: .makeServerConfiguration(
            certificateChain: [.certificate(try NIOSSLCertificate(bytes: Array(try leaf.serializeAsPEM().pemString.utf8), format: .pem))],
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(key.pemRepresentation.utf8), format: .pem))))
        let heard = self.heard
        channel = try ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context))
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Stand(heard: heard, names: names, answer: answer))
                }
            }
            .bind(host: "127.0.0.1", port: 0).wait()
        port = channel.localAddress?.port ?? 0
    }

    var names: [String] { heard.withLock { $0.map(\.name) } }
    var bodies: [Int] { heard.withLock { $0.map(\.body) } }

    func stop() { try? channel.close().wait() }

    final class Stand: ChannelInboundHandler {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart
        let heard: Locked<[(name: String, body: Int)]>
        let names: [String: String]
        let answer: @Sendable (String) -> Answer
        var head: HTTPRequestHead?
        var length = 0

        init(heard: Locked<[(name: String, body: Int)]>, names: [String: String], answer: @escaping @Sendable (String) -> Answer) {
            self.heard = heard
            self.names = names
            self.answer = answer
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case .head(let given):
                head = given
                length = 0
            case .body(let buffer): length += buffer.readableBytes
            case .end:
                guard let head else { return }
                let bearer = head.headers["authorization"].first.map { String($0.dropFirst("Bearer ".count)) } ?? ""
                let name = names[bearer] ?? "unknown"
                let length = self.length
                heard.withLock { $0.append((name, length)) }
                let given = answer(name)
                let body = Array(given.body.utf8)
                var headers = HTTPHeaders()
                headers.add(name: "content-type", value: "application/json")
                headers.add(name: "content-length", value: "\(body.count)")
                for (name, value) in given.headers { headers.add(name: name, value: value) }
                if given.close { headers.add(name: "connection", value: "close") }
                context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: given.status, headers: headers))), promise: nil)
                var buffer = context.channel.allocator.buffer(capacity: body.count)
                buffer.writeBytes(body)
                context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
                let close = given.close
                context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in
                    if close { context.close(promise: nil) }
                }
            }
        }
    }
}

/// An answer, read whole: its status, headers and body.
private final class Reader: ChannelInboundHandler {
    typealias InboundIn = HTTPClientResponsePart
    let promise: EventLoopPromise<(status: Int, headers: [String], body: [UInt8])>
    private var status = 0
    private var headers: [String] = []
    private var body: [UInt8] = []
    private var done = false

    init(promise: EventLoopPromise<(status: Int, headers: [String], body: [UInt8])>) { self.promise = promise }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            status = Int(head.status.code)
            headers = head.headers.map { "\($0.name): \($0.value)" }
        case .body(let buffer): body += Array(buffer.readableBytesView)
        case .end:
            finish(.success((status, headers, body)))
            context.close(promise: nil)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(.failure(error))
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish(.failure(ChannelError.eof))
        context.fireChannelInactive()
    }

    private func finish(_ result: Result<(status: Int, headers: [String], body: [UInt8]), Error>) {
        guard !done else { return }
        done = true
        promise.completeWith(result)
    }
}

final class ClaudeFailoverTests: XCTestCase {
    private static let relayToken = "relay-secret"
    /// Made-up tokens, of a setup-token's shape.
    private static let first = "sk-ant-oat01-" + String(repeating: "fakeFIRST_", count: 8)
    private static let second = "sk-ant-oat01-" + String(repeating: "fakeSECOND", count: 8)
    private static let body = #"{"model":"claude-opus","max_tokens":1,"messages":[{"role":"user","content":"hello"}]}"#

    private var group: MultiThreadedEventLoopGroup!
    private var anthropic: LimitedAnthropic!
    private var interceptor: AnthropicInterceptor!
    private var pool: ClaudeCredentialPool!
    private var relay: RelayListener!
    private var port = 0
    private var proxyCA: AgentProxyCA!
    private var folder: URL!
    private var egress: EgressLog!
    private let lines = Lines()
    private let snapshots = Locked<[ClaudeCredentialPool.Snapshot]>([])
    /// The clock the pool reads.
    private let clock = Locked<Date>(Date(timeIntervalSince1970: 1_900_000_000))
    /// Whether failover is on, and which accounts Anthropic refuses (and how).
    private let failover = Locked<Bool>(true)
    private let refusing = Locked<[String: LimitedAnthropic.Answer]>([:])
    private var reset: Double { clock.withLock { $0.timeIntervalSince1970 } + 2 * 3600 }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-failover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        egress = EgressLog(file: folder.appendingPathComponent("egress.log"))
        group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        proxyCA = try AgentProxyCA.make(now: Date(), scope: .anthropic)
        let upstreamCA = try AgentProxyCA.make(now: Date(), scope: .anthropic)
        let refusing = self.refusing
        anthropic = try LimitedAnthropic(ca: upstreamCA, group: group, names: [Self.first: "first", Self.second: "second"]) { name in
            refusing.withLock { $0[name] } ?? .init(status: .ok, headers: [], body: #"{"type":"message","content":[]}"#, close: false)
        }
        var trust = TLSConfiguration.makeClientConfiguration()
        trust.trustRoots = .certificates([try NIOSSLCertificate(bytes: Array(try upstreamCA.pem.utf8), format: .pem)])
        let upstreamPort = anthropic.port
        let lines = self.lines
        let clock = self.clock
        let failover = self.failover
        let snapshots = self.snapshots
        pool = ClaudeCredentialPool(given: {
            ClaudeCredentialPool.Given(credentials: [.init(name: "first", token: Self.first), .init(name: "second", token: Self.second)],
                                       failover: failover.withLock { $0 })
        }, now: { clock.withLock { $0 } }, log: { lines.add($0) }, changed: { snapshot in snapshots.withLock { $0.append(snapshot) } })
        interceptor = try AnthropicInterceptor(ca: proxyCA, pool: pool, upstream: .init(address: { _ in ("127.0.0.1", upstreamPort) }, tls: trust),
                                               egress: egress, log: { lines.add($0) })
        let proxy = EgressProxy(connect: { agent_proxy_connect_tcp($0.host, $0.port) }, interceptor: Interceptors([interceptor]),
                                egress: egress, log: { lines.add($0) })
        for _ in 0..<20 {
            let candidate = Int.random(in: 20000...45000)
            if let made = RelayListener(port: candidate, relayToken: { Self.relayToken }, proxy: proxy, log: { lines.add($0) }) {
                made.start()
                relay = made
                port = candidate
                break
            }
        }
        guard relay != nil else { throw XCTSkip("no port for the relay listener") }
    }

    override func tearDownWithError() throws {
        relay?.stop()
        interceptor?.stop()
        anthropic?.stop()
        try group?.syncShutdownGracefully()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Anthropic's refusal of a subscription at its limit, as it answers one.
    private func limitRefusal(reset: Double) -> LimitedAnthropic.Answer {
        .init(status: .tooManyRequests,
              headers: [("anthropic-ratelimit-unified-status", "rejected"), ("anthropic-ratelimit-unified-reset", "\(Int(reset))"),
                        ("anthropic-ratelimit-unified-representative-claim", "five_hour"), ("retry-after", "7200")],
              body: #"{"type":"error","error":{"type":"rate_limit_error","message":"This request would exceed your account's rate limit. Please try again later."}}"#,
              close: true)
    }

    /// A container's request through the relay, as Claude Code sends it: the answer.
    private func agent() throws -> (status: Int, headers: [String], body: String) {
        let socket = agent_proxy_connect_tcp("127.0.0.1", UInt16(port))
        guard socket >= 0 else { throw XCTSkip("the relay listener can't be reached") }
        let connect = ProxyProtocolHeader.relayed(lease: "lease-9", relayToken: Self.relayToken).encoded()
            + Array("CONNECT api.anthropic.com:443 HTTP/1.1\r\n\r\n".utf8)
        _ = connect.withUnsafeBytes { write(socket, $0.baseAddress, $0.count) }
        agent_proxy_set_receive_timeout(socket, 10)
        var head: [UInt8] = []
        var byte: UInt8 = 0
        while !head.suffix(4).elementsEqual(Array("\r\n\r\n".utf8)) {
            guard read(socket, &byte, 1) == 1 else {
                close(socket)
                return (0, [], String(decoding: head, as: UTF8.self))
            }
            head.append(byte)
        }
        guard String(decoding: head, as: UTF8.self).hasPrefix("HTTP/1.1 200 ") else {
            close(socket)
            return (0, [], String(decoding: head, as: UTF8.self))
        }
        var trust = TLSConfiguration.makeClientConfiguration()
        trust.trustRoots = .certificates([try NIOSSLCertificate(bytes: Array(try proxyCA.pem.utf8), format: .pem)])
        let context = try NIOSSLContext(configuration: trust)
        let promise = group.next().makePromise(of: (status: Int, headers: [String], body: [UInt8]).self)
        let channel = try ClientBootstrap(group: group)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(try NIOSSLClientHandler(context: context, serverHostname: AnthropicInterceptor.host))
                    try channel.pipeline.syncOperations.addHTTPClientHandlers()
                    try channel.pipeline.syncOperations.addHandler(Reader(promise: promise))
                }
            }
            .withConnectedSocket(socket)
            .wait()
        let body = Array(Self.body.utf8)
        var headers = HTTPHeaders()
        headers.add(name: "host", value: AnthropicInterceptor.host)
        headers.add(name: "authorization", value: "Bearer visor-agent-proxy")
        headers.add(name: "content-type", value: "application/json")
        headers.add(name: "content-length", value: "\(body.count)")
        channel.write(HTTPClientRequestPart.head(HTTPRequestHead(version: .http1_1, method: .POST, uri: "/v1/messages?beta=true", headers: headers)),
                      promise: nil)
        var buffer = channel.allocator.buffer(capacity: body.count)
        buffer.writeBytes(body)
        channel.write(HTTPClientRequestPart.body(.byteBuffer(buffer)), promise: nil)
        channel.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
        let timeout = channel.eventLoop.scheduleTask(in: .seconds(15)) { promise.fail(ChannelError.connectTimeout(.seconds(15))) }
        defer { timeout.cancel() }
        let got = try promise.futureResult.wait()
        try? channel.close().wait()
        return (got.status, got.headers, String(decoding: got.body, as: UTF8.self))
    }

    /// No token in what came back, the log or the egress log.
    private func expectNoToken(_ answers: [(status: Int, headers: [String], body: String)]) throws {
        for token in [Self.first, Self.second] {
            for answer in answers {
                XCTAssertFalse(answer.body.contains(token) || answer.headers.contains { $0.contains(token) }, "answered: \(answer)")
            }
            XCTAssertFalse(lines.all.contains { $0.contains(token) || $0.contains("sk-ant") }, "logged: \(lines.all)")
            let logged = (try? String(contentsOf: egress.file, encoding: .utf8)) ?? ""
            XCTAssertFalse(logged.contains(token) || logged.contains("sk-ant"), logged)
        }
    }

    /// The limit refusal, then failover, then marked until reset, then back.
    func testALimitRefusalGoesOnWithTheNextUntilTheLimitResets() throws {
        let reset = self.reset
        refusing.withLock { $0["first"] = limitRefusal(reset: reset) }
        // Refused at first's limit: sent again, whole, with second, and answered.
        let one = try agent()
        XCTAssertEqual(one.status, 200, one.body)
        XCTAssertEqual(anthropic.names, ["first", "second"])
        XCTAssertEqual(anthropic.bodies, [Self.body.utf8.count, Self.body.utf8.count], "the body sent again whole")
        XCTAssertTrue(lines.all.contains { $0.contains("POST api.anthropic.com/v1/messages refused at first's limit: sent again with second") },
                      "\(lines.all)")
        let marked = pool.snapshot
        XCTAssertEqual(marked.using, "second")
        XCTAssertEqual(marked.marks["first"]?.reason, .limited)
        XCTAssertEqual(marked.marks["first"]?.until.timeIntervalSince1970, Double(Int(reset)), "marked until its reset")
        XCTAssertNil(marked.marks["second"])
        // While first's limit holds, second alone is asked.
        clock.withLock { $0 = $0.addingTimeInterval(3600) }
        let two = try agent()
        XCTAssertEqual(two.status, 200, two.body)
        XCTAssertEqual(anthropic.names, ["first", "second", "second"], "first passed over")
        // Its reset passed: first again, the preferred.
        refusing.withLock { $0 = [:] }
        clock.withLock { $0 = $0.addingTimeInterval(2 * 3600) }
        let three = try agent()
        XCTAssertEqual(three.status, 200, three.body)
        XCTAssertEqual(anthropic.names, ["first", "second", "second", "first"])
        XCTAssertEqual(pool.snapshot.using, "first")
        XCTAssertTrue(pool.snapshot.marks.isEmpty)
        XCTAssertTrue(lines.all.contains { $0.contains("claude: switched from first to second: first is at its limit until") }, "\(lines.all)")
        XCTAssertTrue(lines.all.contains { $0.contains("claude: switched back from second to first, the preferred one") }, "\(lines.all)")
        XCTAssertFalse(snapshots.withLock { $0 }.isEmpty, "each change told")
        XCTAssertEqual(egress.entries().filter { $0.route == .anthropic && $0.outcome == .forwarded }.count, 4, "each send a line")
        try expectNoToken([one, two, three])
    }

    /// Both at their limits: the second's refusal goes back as it came,
    /// each sent once; both marked.
    func testWithBothAtTheirLimitsTheRefusalGoesBack() throws {
        let reset = self.reset
        refusing.withLock { $0 = ["first": limitRefusal(reset: reset), "second": limitRefusal(reset: reset)] }
        let answer = try agent()
        XCTAssertEqual(answer.status, 429, answer.body)
        XCTAssertTrue(answer.headers.contains("anthropic-ratelimit-unified-status: rejected"), "\(answer.headers)")
        XCTAssertEqual(anthropic.names, ["first", "second"], "sent again once, no more")
        XCTAssertEqual(Set(pool.snapshot.marks.keys), ["first", "second"])
        try expectNoToken([answer])
    }

    /// A 429 that isn't the account's limit (a burst): back as it came, sent once, nothing marked.
    func testA429ThatIsntALimitGoesBackAsItCame() throws {
        refusing.withLock {
            $0["first"] = .init(status: .tooManyRequests, headers: [("retry-after", "3")],
                                body: #"{"type":"error","error":{"type":"rate_limit_error","message":"Too many requests."}}"#, close: false)
        }
        let answer = try agent()
        XCTAssertEqual(answer.status, 429, answer.body)
        XCTAssertTrue(answer.body.contains("Too many requests."), answer.body)
        XCTAssertEqual(anthropic.names, ["first"])
        XCTAssertTrue(pool.snapshot.marks.isEmpty)
    }

    /// Failover off: the refusal goes back, the account marked, and the
    /// next request goes with it still.
    func testWithFailoverOffTheRefusalGoesBack() throws {
        failover.withLock { $0 = false }
        let reset = self.reset
        refusing.withLock { $0["first"] = limitRefusal(reset: reset) }
        XCTAssertEqual(try agent().status, 429)
        XCTAssertEqual(pool.snapshot.marks["first"]?.reason, .limited)
        XCTAssertEqual(try agent().status, 429)
        XCTAssertEqual(anthropic.names, ["first", "first"], "never the second")
    }

    /// Claude Code's form of the refusal, "Claude AI usage limit
    /// reached|<reset>", and the reset's other places; an hour when none.
    func testTheLimitsResetIsReadWhereverItIs() {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let body = Array(#"{"type":"error","error":{"type":"rate_limit_error","message":"Claude AI usage limit reached|1900003600"}}"#.utf8)
        XCTAssertEqual(ClaudeLimit.until(status: .tooManyRequests, headers: [:], body: body, now: now)?.timeIntervalSince1970, 1_900_003_600)
        XCTAssertNil(ClaudeLimit.until(status: .badRequest, headers: [:], body: body, now: now), "a 429 alone")
        XCTAssertEqual(ClaudeLimit.until(status: .tooManyRequests, headers: ["anthropic-ratelimit-unified-status": "rejected"], body: [], now: now),
                       now.addingTimeInterval(3600), "an hour, with no reset given")
        let windows: HTTPHeaders = ["anthropic-ratelimit-unified-status": "rejected", "anthropic-ratelimit-unified-5h-status": "allowed",
                                    "anthropic-ratelimit-unified-5h-reset": "1900001000", "anthropic-ratelimit-unified-7d-status": "rejected",
                                    "anthropic-ratelimit-unified-7d-reset": "1900090000"]
        XCTAssertEqual(ClaudeLimit.until(status: .tooManyRequests, headers: windows, body: [], now: now)?.timeIntervalSince1970, 1_900_090_000,
                       "the rejected window's")
        XCTAssertEqual(ClaudeLimit.until(status: .tooManyRequests, headers: ["anthropic-ratelimit-unified-status": "rejected", "retry-after": "120"],
                                         body: [], now: now), now.addingTimeInterval(120))
        XCTAssertNil(ClaudeLimit.until(status: .tooManyRequests, headers: ["anthropic-ratelimit-unified-status": "allowed"],
                                       body: Array(#"{"error":{"message":"Overloaded"}}"#.utf8), now: now))
    }
}

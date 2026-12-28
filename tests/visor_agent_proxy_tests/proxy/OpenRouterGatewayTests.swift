// OpenRouter through agent-proxy end to end (docs/containers.md,
// "OpenRouter's key"): a container's stream through the relay listener, its
// CONNECT to openrouter.agent.internal, and its requests in plain HTTP, to a
// stand-in for OpenRouter over TLS.

import CAgentProxyPOSIX
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
@testable import VisorAgentProxy
import XCTest

/// OpenRouter played over TLS: each request kept, and answered by its path.
private final class FakeOpenRouter: Sendable {
    let port: Int
    let heard = Locked<[(line: String, headers: HTTPHeaders, body: String)]>([])
    /// What it answers next, in place of its own: a status and a body.
    let next = Locked<(Int, String)?>(nil)
    /// Lets the second half of a streamed answer go.
    let goOn = DispatchSemaphore(value: 0)
    private let channel: Channel

    init(ca: AgentProxyCA, group: EventLoopGroup) throws {
        let (leaf, key) = try ca.leaf(forEntry: OpenRouterGateway.host)
        let context = try NIOSSLContext(configuration: .makeServerConfiguration(
            certificateChain: [.certificate(try NIOSSLCertificate(bytes: Array(try leaf.serializeAsPEM().pemString.utf8), format: .pem))],
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(key.pemRepresentation.utf8), format: .pem))))
        let heard = self.heard, next = self.next, goOn = self.goOn
        channel = try ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context))
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Handler(heard: heard, next: next, goOn: goOn))
                }
            }
            .bind(host: "127.0.0.1", port: 0).wait()
        port = channel.localAddress?.port ?? 0
    }

    func stop() { try? channel.close().wait() }

    private final class Handler: ChannelInboundHandler {
        typealias InboundIn = HTTPServerRequestPart
        let heard: Locked<[(line: String, headers: HTTPHeaders, body: String)]>
        let next: Locked<(Int, String)?>
        let goOn: DispatchSemaphore
        var head: HTTPRequestHead?
        var body = ""

        init(heard: Locked<[(line: String, headers: HTTPHeaders, body: String)]>, next: Locked<(Int, String)?>, goOn: DispatchSemaphore) {
            self.heard = heard
            self.next = next
            self.goOn = goOn
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case .head(let given):
                head = given
                body = ""
            case .body(let buffer): body += String(buffer: buffer)
            case .end:
                guard let head else { return }
                let got = (line: "\(head.method.rawValue) \(head.uri)", headers: head.headers, body: body)
                heard.withLock { $0.append(got) }
                let channel = context.channel
                var headers = HTTPHeaders([("set-cookie", "a=b"), ("x-echo", head.headers.first(name: "authorization") ?? "")])
                let said = next.withLock { said in
                    defer { said = nil }
                    return said
                }
                guard let (status, text) = said else {
                    // A model's words, as they come: the second half when it's let go.
                    headers.add(name: "content-type", value: "text/event-stream")
                    channel.write(HTTPServerResponsePart.head(.init(version: .http1_1, status: .ok, headers: headers)), promise: nil)
                    channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(string: "data: one\n\n"))), promise: nil)
                    let goOn = self.goOn
                    Thread.detachNewThread {
                        goOn.wait()
                        channel.write(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(string: "data: two\n\n"))), promise: nil)
                        channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
                    }
                    return
                }
                headers.add(name: "content-length", value: "\(text.utf8.count)")
                channel.write(HTTPServerResponsePart.head(.init(version: .http1_1, status: .init(statusCode: status), headers: headers)), promise: nil)
                channel.write(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(string: text))), promise: nil)
                channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
            }
        }
    }
}

final class OpenRouterGatewayTests: XCTestCase {
    private static let key = "sk-or-v1-" + String(repeating: "Zq9_", count: 12)
    private static let tokens = ["visor-sessions": "sessions-token", "visor-admin": "admin-token"]
    private var group: MultiThreadedEventLoopGroup!
    private var router: FakeOpenRouter!
    private var gateway: OpenRouterGateway!
    private var relay: RelayListener!
    private var port = 0
    private var folder: URL!
    private var egress: EgressLog!
    private let lines = Lines()
    private let kept = Locked<Result<String, OpenRouterCredential.Unavailable>>(.success(OpenRouterGatewayTests.key))
    private let answers = Locked<[Bool]>([])
    private let asked = Locked<[Bool]>([])

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("openrouter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        egress = EgressLog(file: folder.appendingPathComponent("egress.log"))
        group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let ca = try AgentProxyCA.make(now: Date(), scope: .entries)
        router = try FakeOpenRouter(ca: ca, group: group)
        var trust = TLSConfiguration.makeClientConfiguration()
        trust.trustRoots = .certificates([try NIOSSLCertificate(bytes: Array(try ca.pem.utf8), format: .pem)])
        let lines = self.lines, kept = self.kept, answers = self.answers, asked = self.asked
        gateway = try OpenRouterGateway(lease: "visor-sessions",
                                        credential: OpenRouterCredential(key: { showsKey in
                                            asked.withLock { $0.append(showsKey) }
                                            return kept.withLock { $0 }
                                        }, answered: { _, taken in answers.withLock { $0.append(taken) } }),
                                        upstream: .init(address: ("127.0.0.1", router.port), tls: trust), egress: egress, log: { lines.add($0) })
        let proxy = EgressProxy(egress: egress, log: { lines.add($0) })
        for _ in 0..<20 {
            let candidate = Int.random(in: 20000...45000)
            if let made = RelayListener(port: candidate, relayTokens: { Self.tokens[$0] }, proxy: proxy, openRouter: gateway, log: { lines.add($0) }) {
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
        gateway?.stop()
        router?.stop()
        try group?.syncShutdownGracefully()
        try? FileManager.default.removeItem(at: folder)
    }

    /// A stream through the relay as `lease`'s, its CONNECT made: the socket
    /// and what the CONNECT was answered.
    private func open(_ lease: String = "visor-sessions", token: String? = nil, to: String = "openrouter.agent.internal:80") -> (Int32, String) {
        let socket = agent_proxy_connect_tcp("127.0.0.1", UInt16(port))
        agent_proxy_set_receive_timeout(socket, 10)
        send(socket, ProxyProtocolHeader.relayed(lease: lease, relayToken: token ?? Self.tokens[lease] ?? "none").encoded()
            + Array("CONNECT \(to) HTTP/1.1\r\n\r\n".utf8))
        return (socket, until(socket) { $0.hasSuffix("\r\n\r\n") })
    }

    private func send(_ socket: Int32, _ bytes: [UInt8]) {
        _ = bytes.withUnsafeBytes { write(socket, $0.baseAddress, $0.count) }
    }

    /// What comes until `done` says so, or the stream ends.
    private func until(_ socket: Int32, _ done: (String) -> Bool) -> String {
        var got: [UInt8] = []
        var byte: UInt8 = 0
        while !done(String(decoding: got, as: UTF8.self)), read(socket, &byte, 1) == 1 { got.append(byte) }
        return String(decoding: got, as: UTF8.self)
    }

    /// One request on a stream of its own, answered with a Content-Length.
    private func ask(_ line: String, headers: String = "", body: String = "") -> String {
        let (socket, opened) = open()
        XCTAssertTrue(opened.hasPrefix("HTTP/1.1 200"), opened)
        defer { close(socket) }
        send(socket, Array("\(line) HTTP/1.1\r\nHost: openrouter.agent.internal\r\n\(headers)Content-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8))
        return answer(socket)
    }

    private func answer(_ socket: Int32) -> String {
        let head = until(socket) { $0.hasSuffix("\r\n\r\n") }
        let length = head.lowercased().split(separator: "\r\n").first { $0.hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
        return head + until(socket) { $0.utf8.count >= length }
    }

    func testAModelsAnswerStreamsWithTheKeyInPlaceOfTheAgents() throws {
        let (socket, _) = open()
        defer { close(socket) }
        let body = #"{"model":"a/b","stream":true}"#
        send(socket, Array(("POST /api/v1/messages?beta=true HTTP/1.1\r\nHost: openrouter.agent.internal\r\nAuthorization: Bearer placeholder\r\n"
            + "X-Api-Key: mine\r\nCookie: c=d\r\nProxy-Authorization: Basic x\r\nX-Forwarded-For: 10.0.0.1\r\nX-Title: a harness\r\n"
            + "Content-Length: \(body.utf8.count)\r\n\r\n\(body)").utf8))
        // The first half is here before the second is said.
        let first = until(socket) { $0.contains("data: one") }
        XCTAssertTrue(first.contains("data: one"), first)
        router.goOn.signal()
        let all = first + until(socket) { $0.contains("0\r\n\r\n") }
        XCTAssertTrue(all.contains("data: two"), all)
        XCTAssertFalse(all.contains(Self.key), all)
        XCTAssertFalse(all.lowercased().contains("set-cookie"), all)
        let heard = try XCTUnwrap(router.heard.withLock { $0 }.first)
        XCTAssertEqual(heard.line, "POST /api/v1/messages?beta=true")
        XCTAssertEqual(heard.body, #"{"provider":{"data_collection":"deny","zdr":true},"model":"a/b","stream":true}"#)
        XCTAssertEqual(heard.headers["content-length"], ["\(heard.body.utf8.count)"])
        XCTAssertEqual(heard.headers["authorization"], ["Bearer " + Self.key])
        XCTAssertEqual(heard.headers["host"], ["openrouter.ai"])
        XCTAssertEqual(heard.headers["x-title"], ["a harness"])
        for name in ["x-api-key", "cookie", "proxy-authorization", "x-forwarded-for"] { XCTAssertTrue(heard.headers[name].isEmpty, name) }
        XCTAssertEqual(answers.withLock { $0 }, [true])
        // The same stream takes another request.
        router.next.withLock { $0 = (200, "{}") }
        send(socket, Array("GET /api/v1/models HTTP/1.1\r\nHost: openrouter.agent.internal\r\n\r\n".utf8))
        XCTAssertTrue(answer(socket).hasPrefix("HTTP/1.1 200"))
        XCTAssertEqual(answers.withLock { $0 }, [true], "a list anyone may read says nothing of the key")
        let entries = egress.entries()
        XCTAssertTrue(entries.contains { $0.route == .openRouter && $0.method == "POST" && $0.pathClass == "/api/v1/messages" && $0.outcome == .forwarded },
                      "\(entries)")
        let logged = try String(contentsOf: egress.file, encoding: .utf8) + lines.all.joined()
        XCTAssertFalse(logged.contains(Self.key))
    }

    /// Every request that runs a model says which providers it may run at,
    /// whatever the agent sent; the rest of it as it came.
    func testARequestRunsOnlyWhereItIsNotKept() {
        func asked(_ body: String, encoding: String? = nil) -> String {
            switch OpenRouterPrivacy.asked(Array(body.utf8), encoding: encoding) {
            case .success(let bytes): String(decoding: bytes, as: UTF8.self)
            case .failure(let refusal): "\(refusal.status.code)"
            }
        }
        XCTAssertEqual(asked(#" { "model" : "z-ai/glm-5.3", "n": 1.0, "s": "a\/b" }"#),
                       #" {"provider":{"data_collection":"deny","zdr":true}, "model" : "z-ai/glm-5.3", "n": 1.0, "s": "a\/b" }"#)
        let own = #"{"provider":{"data_collection":"deny"},"#
        for model in ["claude-opus-5-6", "anthropic/claude-opus-5.6", "~anthropic/claude-opus-latest", "openai/gpt-6.3-astra"] {
            XCTAssertEqual(asked(#"{"model":"\#(model)"}"#), own + #""model":"\#(model)"}"#)
        }
        for body in [#"{"model":"openai/gpt-oss-120b"}"#, #"{"model":"claude-opus-5-6","models":["a/b"]}"#, #"{"model":"claude-opus-5-6","fallbacks":[]}"#,
                     #"{"input":"x"}"#, "{}"] {
            XCTAssertTrue(asked(body).hasPrefix(#"{"provider":{"data_collection":"deny","zdr":true}"#), asked(body))
            XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(asked(body).utf8)), asked(body))
        }
        // Its own preferences stay, but for these; written any way.
        XCTAssertEqual(asked(#"{"model":"a/b","provi\u0064er":{"zdr":false,"data_collection":"allow","sort":"price"}}"#),
                       #"{"model":"a/b","provider":{"data_collection":"deny","sort":"price","zdr":true}}"#)
        XCTAssertEqual(asked(#"{"model":"a/b","provider":null}"#), #"{"model":"a/b","provider":{"data_collection":"deny","zdr":true}}"#)
        XCTAssertEqual([asked("[]"), asked("no"), asked("{}", encoding: "zstd")], ["400", "400", "415"])
        // What it says twice, one reader may take one way and another the
        // other; the same words deeper in, or as a value, are only words.
        for twice in [#"{"model":"claude-opus-5-6","model":"z-ai/glm-5.3"}"#, #"{"model":"claude-opus-5-6","x":[{"a":"\"}"}],"mod\u0065l":"a/b"}"#,
                      #"{"provider":{},"model":"a/b","provider":null}"#, #"{"model":"gpt-6","models":[],"models":["a/b"]}"#] {
            XCTAssertEqual(asked(twice), "400", twice)
        }
        XCTAssertTrue(asked(#"{"model":"gpt-6","input":[{"model":"a"},{"model":"b","model":"model"}],"x":"model","y":"\\"}"#).hasPrefix(own))
        XCTAssertEqual(asked(#"{"model":"gpt-6"}"#.unicodeScalars.map { "\($0)\0" }.joined()), "400")
        // One that can't be read never goes on.
        XCTAssertTrue(ask("POST /api/v1/responses", body: "no").hasPrefix("HTTP/1.1 400"))
        XCTAssertTrue(ask("POST /api/v1/messages", headers: "Content-Encoding: zstd\r\n", body: "{}").hasPrefix("HTTP/1.1 415"))
        XCTAssertTrue(router.heard.withLock { $0 }.isEmpty)
    }

    func testOnlyWhatRunsAModelGoesOn() {
        for line in ["GET /api/v1/keys", "POST /api/v1/keys", "DELETE /api/v1/key", "GET /api/v1/credits", "POST /api/v1/key", "GET /", "GET /api/v1/key/",
                     "GET /api/v1/models/../keys", "GET /api/v1//keys", "GET /api/v1/models%2F..%2Fkeys", "GET /api/v1/%6Beys", "GET //api/v1/key",
                     "GET https://openrouter.ai/api/v1/keys", "POST /api/v1/messages/", "GET /api/v1/messages", "GET /api/v1/key;/../keys"] {
            let said = ask(line)
            XCTAssertTrue(said.hasPrefix("HTTP/1.1 403"), "\(line): \(said)")
        }
        XCTAssertTrue(router.heard.withLock { $0 }.isEmpty)
        XCTAssertTrue(egress.entries().contains { $0.route == .openRouter && $0.outcome == .refused && $0.method == "DELETE" })
    }

    func testOnlyTheSessionsContainerMayAsk() {
        let (admin, refused) = open("visor-admin")
        close(admin)
        XCTAssertTrue(refused.hasPrefix("HTTP/1.1 403"), refused)
        // Naming the Sessions container with another's token, or none known.
        for (lease, token) in [("visor-sessions", "admin-token"), ("visor-other", "sessions-token")] {
            let (socket, said) = open(lease, token: token)
            close(socket)
            XCTAssertEqual(said, "", "\(lease): closed unanswered")
        }
        // Its name on another port is none of the proxy's.
        let (other, said) = open(to: "openrouter.agent.internal:443")
        close(other)
        XCTAssertTrue(said.hasPrefix("HTTP/1.1 403"), said)
        XCTAssertTrue(router.heard.withLock { $0 }.isEmpty)
    }

    func testAKeyTurnedDownAndNoCreditAreSaidInWords() {
        router.next.withLock { $0 = (401, #"{"error":{"message":"User not found.","code":401}}"#) }
        var said = ask("POST /api/v1/responses", body: "{}")
        XCTAssertTrue(said.hasPrefix("HTTP/1.1 401") && said.contains("paste a new one in Visor's Settings"), said)
        XCTAssertEqual(answers.withLock { $0 }, [false])
        router.next.withLock { $0 = (402, #"{"error":{"message":"Requires more credits, \#(Self.key)","code":402}}"#) }
        said = ask("POST /api/v1/messages", body: "{}")
        XCTAssertTrue(said.hasPrefix("HTTP/1.1 402") && said.contains("no credit left") && said.contains("Requires more credits"), said)
        XCTAssertFalse(said.contains(Self.key), said)
        // Another error is OpenRouter's own, the key masked.
        router.next.withLock { $0 = (400, "bad \(Self.key) request") }
        said = ask("POST /api/v1/messages", body: "{}")
        XCTAssertTrue(said.hasPrefix("HTTP/1.1 400") && said.contains("bad ***"), said)
        XCTAssertFalse(said.contains(Self.key), said)
        // A redirect goes back; it isn't followed.
        router.next.withLock { $0 = (302, "") }
        XCTAssertTrue(ask("GET /api/v1/models").hasPrefix("HTTP/1.1 302"))
        XCTAssertEqual(router.heard.withLock { $0 }.count, 4)
    }

    func testASpendingLimitReachedIsSaidInWords() {
        func answer(_ status: Int, _ source: String, _ message: String) -> String {
            router.next.withLock { $0 = (status, #"{"error":{"message":"\#(message) \#(Self.key)","code":\#(status),"metadata":{"limit_source":"\#(source)"}}}"#) }
            let said = ask("POST /api/v1/messages", body: "{}")
            XCTAssertTrue(said.hasPrefix("HTTP/1.1 \(status)") && said.contains(message), said)
            XCTAssertFalse(said.contains(Self.key), said)
            return said
        }
        XCTAssertTrue(answer(403, "openrouter_key_limit", "Key limit exceeded.").contains("kept in Visor has reached its spending limit"))
        XCTAssertTrue(answer(403, "openrouter_workspace_budget", "Budget limit exceeded.").contains("limit on the OpenRouter account"))
        XCTAssertTrue(answer(402, "openrouter_in_flight_budget", "Too much.").contains("wait a little"))
        XCTAssertTrue(answer(403, "", "Key limit exceeded (monthly limit).").contains("limit at OpenRouter is reached"))
        // Refused for another reason: OpenRouter's own answer, as it is.
        let other = answer(403, "", "Blocked by a filter.")
        XCTAssertFalse(other.contains("It said") || other.contains("spending limit"), other)
        XCTAssertEqual(answers.withLock { $0 }, [true, true, true, true, true], "the key itself is good")
    }

    func testOnlyARequestThatShowsTheKeyIsGoodMayAskAgain() {
        for request in ["GET /api/v1/models", "GET /api/v1/ori/launch-settings", "GET /api/v1/models/user", "GET /api/v1/key"] {
            router.next.withLock { $0 = (200, "{}") }
            _ = ask(request)
        }
        XCTAssertEqual(asked.withLock { $0 }, [false, false, true, true])
    }

    func testTheKeysStatusComesWithoutWhoseItIs() {
        router.next.withLock { $0 = (200, #"{"data":{"label":"sk-or-v1-abc...xyz","limit":20,"usage":1,"usage_daily":1,"creator_user_id":"user_1","organization_id":"org_1"}}"#) }
        let said = ask("GET /api/v1/key")
        XCTAssertTrue(said.hasPrefix("HTTP/1.1 200") && said.contains(#""limit":20"#) && said.contains("usage_daily"), said)
        XCTAssertFalse(said.contains("user_1") || said.contains("org_1"), said)
    }

    func testWithNoKeyNothingGoesOn() {
        kept.withLock { $0 = .failure(.init("Visor has no OpenRouter key")) }
        XCTAssertTrue(ask("POST /api/v1/messages", body: "{}").hasPrefix("HTTP/1.1 401"))
        kept.withLock { $0 = .failure(.init("the keychain is locked", later: true)) }
        let said = ask("POST /api/v1/messages", body: "{}")
        XCTAssertTrue(said.hasPrefix("HTTP/1.1 503") && said.contains("the keychain is locked"), said)
        XCTAssertTrue(router.heard.withLock { $0 }.isEmpty)
    }
}

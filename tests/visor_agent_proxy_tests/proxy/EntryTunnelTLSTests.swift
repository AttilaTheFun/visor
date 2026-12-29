// An https entry through the relay (docs/agent-proxy-host-rules.md): a
// container's CONNECT to the entry's host opened with a leaf of the entries'
// authority, its request given the entry's header inside that TLS, and the
// host reached over TLS of its own, checked by its name. Without the
// authority the connection is closed, never a plain tunnel; and a plain
// request to an https entry's host never carries its header in the clear.

import CAgentProxyPOSIX
import Crypto
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOTLS
import SwiftASN1
@testable import VisorAgentProxy
import X509
import XCTest

/// An https host played: it answers each request 200 and keeps its headers.
private final class TLSHost: Sendable {
    let port: Int
    let heard = Locked<[[String: String]]>([])
    private let channel: Channel

    /// `leaves`: it closes as soon as TLS is agreed on.
    convenience init(ca: AgentProxyCA, host: String, group: EventLoopGroup, leaves: Bool = false) throws {
        let (leaf, key) = try ca.leaf(forEntry: host)
        try self.init(leaf, key, group: group, leaves: leaves)
    }

    init(_ leaf: Certificate, _ key: P256.Signing.PrivateKey, group: EventLoopGroup, leaves: Bool = false) throws {
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(try NIOSSLCertificate(bytes: Array(try leaf.serializeAsPEM().pemString.utf8), format: .pem))],
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(key.pemRepresentation.utf8), format: .pem)))
        // In TLS 1.2 the server speaks last: its goodbye comes right behind.
        if leaves { configuration.maximumTLSVersion = .tlsv12 }
        let context = try NIOSSLContext(configuration: configuration)
        let heard = self.heard
        channel = try ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context))
                    if leaves { return try channel.pipeline.syncOperations.addHandler(Leaver()) }
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Keeper(heard: heard))
                }
            }
            .bind(host: "127.0.0.1", port: 0).wait()
        port = channel.localAddress?.port ?? 0
    }

    func stop() { try? channel.close().wait() }

    final class Leaver: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            if case TLSUserEvent.handshakeCompleted? = event as? TLSUserEvent { context.close(promise: nil) }
        }
    }

    final class Keeper: ChannelInboundHandler {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart
        let heard: Locked<[[String: String]]>
        var head: HTTPRequestHead?

        init(heard: Locked<[[String: String]]>) { self.heard = heard }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case .head(let given): head = given
            case .body: break
            case .end:
                guard let head else { return }
                var seen: [String: String] = ["request": "\(head.method.rawValue) \(head.uri)"]
                for (name, value) in head.headers { seen[name.lowercased()] = value }
                heard.withLock { $0.append(seen) }
                var headers = HTTPHeaders()
                headers.add(name: "content-length", value: "2")
                context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .ok, headers: headers))), promise: nil)
                var buffer = context.channel.allocator.buffer(capacity: 2)
                buffer.writeString("ok")
                context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
                let sent = context.writeAndFlush(wrapOutboundOut(.end(nil)))
                // As HTTP says: closed after the answer where it's asked.
                if !head.isKeepAlive {
                    let channel = context.channel
                    sent.whenComplete { _ in channel.close(promise: nil) }
                }
            }
        }
    }
}

/// An answer's status, or the error that ended it.
private final class StatusCollector: ChannelInboundHandler {
    typealias InboundIn = HTTPClientResponsePart
    let promise: EventLoopPromise<Int>
    private var status = 0
    private var done = false

    init(promise: EventLoopPromise<Int>) { self.promise = promise }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head): status = Int(head.status.code)
        case .body: break
        case .end: finish(.success(status))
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

    private func finish(_ result: Result<Int, Error>) {
        guard !done else { return }
        done = true
        promise.completeWith(result)
    }
}

final class EntryTunnelTLSTests: XCTestCase {
    private static let relayToken = "relay-secret"
    private static let entryHost = "studio.example"
    private static let entryPort = 7481
    private var group: MultiThreadedEventLoopGroup!
    private var host: TLSHost!
    private var proxyCA: AgentProxyCA!
    private var upstreamTrust = TLSConfiguration.makeClientConfiguration()

    override func setUpWithError() throws {
        group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        proxyCA = try AgentProxyCA.make(now: Date(), scope: .entries)
        let upstreamCA = try AgentProxyCA.make(now: Date(), scope: .entries)
        host = try TLSHost(ca: upstreamCA, host: Self.entryHost, group: group)
        upstreamTrust.trustRoots = .certificates([try NIOSSLCertificate(bytes: Array(try upstreamCA.pem.utf8), format: .pem)])
    }

    override func tearDownWithError() throws {
        host?.stop()
        try group?.syncShutdownGracefully()
    }

    /// An https MCP server through the pass-through: reached inside TLS by its name with the entry's token, checked
    /// by its certificate; one this computer doesn't trust, one of another name, or a server that speaks no TLS is
    /// never sent the token, and the caller is told why.
    func testThePassThroughReachesAnHTTPSServerByItsCertificateAlone() throws {
        func answer(_ trust: TLSConfiguration, url: String) throws -> String {
            let tls = try UpstreamTLS(trust, within: .seconds(5))
            var proxy: NativeMCPProxy?
            for _ in 0..<20 where proxy == nil {
                proxy = NativeMCPProxy(port: UInt16.random(in: 20000...45000),
                                       endpoints: { [NativeMCPProxy.Endpoint(name: "tools", url: url, headers: ["Authorization": "Bearer key-1"])] },
                                       admits: { $0 == "one-token" }, secret: { _, _ in nil }, tls: tls)
            }
            let running = try XCTUnwrap(proxy, "no free port")
            running.start()
            defer { running.stop() }
            let connection = agent_proxy_connect_tcp("127.0.0.1", running.port)
            defer { close(connection) }
            agent_proxy_set_receive_timeout(connection, 10)
            let request = Array("POST /mcp/tools HTTP/1.1\r\nHost: x\r\nX-Visor-Proxy: one-token\r\nContent-Length: 2\r\n\r\n{}".utf8)
            _ = request.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
            var answer = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(connection, $0.baseAddress, $0.count) }
                if count <= 0 { break }
                answer.append(contentsOf: buffer[0..<count])
            }
            return String(decoding: answer, as: UTF8.self)
        }
        // The stand-in under the one name a test's machine resolves.
        let ca = try AgentProxyCA.make(now: Date(), scope: .entries)
        let local = try TLSHost(ca: ca, host: "localhost", group: group)
        defer { local.stop() }
        var trust = TLSConfiguration.makeClientConfiguration()
        trust.trustRoots = .certificates([try NIOSSLCertificate(bytes: Array(try ca.pem.utf8), format: .pem)])
        let taken = try answer(trust, url: "https://localhost:\(local.port)/mcp?x=1")
        XCTAssertTrue(taken.hasPrefix("HTTP/1.1 200"), taken)
        let heard = local.heard.withLock { $0 }
        XCTAssertEqual(heard.map { $0["request"] }, ["POST /mcp?x=1"])
        XCTAssertEqual(heard.first?["authorization"], "Bearer key-1")
        XCTAssertEqual(heard.first?["host"], "localhost:\(local.port)")
        XCTAssertNil(heard.first?["x-visor-proxy"], "the sessions' token stops at the pass-through")

        let untrusted = try answer(.makeClientConfiguration(), url: "https://localhost:\(local.port)/mcp")
        XCTAssertTrue(untrusted.hasPrefix("HTTP/1.1 502") && untrusted.contains("certificate"), untrusted)
        let anothers = try answer(upstreamTrust, url: "https://localhost:\(host.port)/mcp")
        XCTAssertTrue(anothers.hasPrefix("HTTP/1.1 502") && anothers.contains("certificate"), anothers)
        let plain = try XCTUnwrap(FakeEndpoint())
        defer { plain.stop() }
        let spokeNone = try answer(trust, url: "https://localhost:\(plain.port)/mcp")
        XCTAssertTrue(spokeNone.hasPrefix("HTTP/1.1 502"), spokeNone)
        XCTAssertEqual(local.heard.withLock { $0.count }, 1)
        XCTAssertTrue(host.heard.withLock { $0.isEmpty }, "nothing sent where the certificate isn't its own")
        XCTAssertFalse(plain.requests.withLock { $0 }.joined().contains("key-1"))
    }

    /// The certificate must be for the server's name; or, given by its IP
    /// address, which TLS can't name, for that address.
    func testTheCertificateIsForWhatTheServerWasAskedForBy() throws {
        func opened(_ names: SubjectAlternativeNames, host: String = "127.0.0.1") throws -> String {
            let key = P256.Signing.PrivateKey()
            let name = try DistinguishedName { CommonName("127.0.0.1") }
            let own = try Certificate(version: .v3, serialNumber: Certificate.SerialNumber(), publicKey: .init(key.publicKey),
                                      notValidBefore: Date(timeIntervalSinceNow: -3600), notValidAfter: Date(timeIntervalSinceNow: 3600), issuer: name, subject: name,
                                      signatureAlgorithm: .ecdsaWithSHA256, extensions: try Certificate.Extensions { names }, issuerPrivateKey: .init(key))
            let server = try TLSHost(own, key, group: group)
            defer { server.stop() }
            var trust = TLSConfiguration.makeClientConfiguration()
            trust.trustRoots = .certificates([try NIOSSLCertificate(bytes: Array(try own.serializeAsPEM().pemString.utf8), format: .pem)])
            let tls = try UpstreamTLS(trust, within: .seconds(5))
            defer { tls.stop() }
            let (socket, why) = tls.open(agent_proxy_connect_tcp("127.0.0.1", UInt16(server.port)), host: host)
            if let socket { close(socket) }
            return why
        }
        func address(_ last: UInt8) -> GeneralName { .ipAddress(ASN1OctetString(contentBytes: [127, 0, 0, last])) }
        XCTAssertEqual(try opened(SubjectAlternativeNames([address(1)])), "")
        for other in [SubjectAlternativeNames([address(2)]), SubjectAlternativeNames([.dnsName("127.0.0.1")]), SubjectAlternativeNames([.dnsName("localhost")])] {
            let why = try opened(other)
            XCTAssertTrue(why.contains("certificate isn't one this computer trusts for 127.0.0.1"), why)
        }
        let tools = "tools.studio.example"
        for its in [[GeneralName.dnsName(tools)], [.dnsName("*.studio.example")], [address(1), .dnsName("Tools.Studio.Example")]] {
            XCTAssertEqual(try opened(SubjectAlternativeNames(its), host: tools), "", "\(its)")
        }
        for others in [[address(1)], [address(1), .dnsName("studio.example")], [address(1), .dnsName("*.example")], [.dnsName("other.studio.example")]] {
            let why = try opened(SubjectAlternativeNames(others), host: tools)
            XCTAssertTrue(why.contains("certificate isn't one this computer trusts for \(tools)"), "\(others): \(why)")
        }
        XCTAssertFalse(ServerNameCheck.isFor(".studio.example", names: ["*.studio.example"]))
        XCTAssertTrue(ServerNameCheck.isFor("tools.studio.example.", names: ["tools.studio.example"]))
    }

    /// A server that leaves as soon as TLS is agreed on, many times over:
    /// each socket is closed once, by the one it belongs to. One closed
    /// twice takes another connection's, opened since under its number.
    func testAServerThatLeavesAfterTheHandshakeClosesNothingElse() throws {
        let ca = try AgentProxyCA.make(now: Date(), scope: .entries)
        let leaving = try TLSHost(ca: ca, host: "localhost", group: group, leaves: true)
        defer { leaving.stop() }
        let staying = try TLSHost(ca: ca, host: "localhost", group: group)
        defer { staying.stop() }
        var trust = TLSConfiguration.makeClientConfiguration()
        trust.trustRoots = .certificates([try NIOSSLCertificate(bytes: Array(try ca.pem.utf8), format: .pem)])
        let tls = try UpstreamTLS(trust, within: .seconds(5))
        defer { tls.stop() }
        var others: [Int32] = []
        defer { others.forEach { close($0) } }
        var refused = 0
        for _ in 0..<200 {
            let socket = agent_proxy_connect_tcp("127.0.0.1", UInt16(leaving.port))
            guard socket >= 0 else { continue }
            let (joined, why) = tls.open(socket, host: "localhost")
            // Another connection's, at once under whatever number is free.
            others.append(dup(0))
            if let joined { close(joined) } else {
                refused += 1
                XCTAssertFalse(why.isEmpty)
            }
        }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertGreaterThan(refused, 0, "none left early enough to try it")
        XCTAssertEqual(others.filter { fcntl($0, F_GETFD) < 0 }.count, 0, "of \(others.count) others' sockets, closed under them")

        let (joined, why) = tls.open(agent_proxy_connect_tcp("127.0.0.1", UInt16(staying.port)), host: "localhost")
        let connection = try XCTUnwrap(joined, why)
        defer { close(connection) }
        agent_proxy_set_receive_timeout(connection, 10)
        let request = Array("GET /mcp HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n".utf8)
        _ = request.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
        var answer = [UInt8](repeating: 0, count: 12)
        XCTAssertEqual(answer.withUnsafeMutableBytes { read(connection, $0.baseAddress, $0.count) }, 12)
        XCTAssertEqual(String(decoding: answer, as: UTF8.self), "HTTP/1.1 200")
    }

    /// The relay, its entries' https host the stand-in (dialled at its port),
    /// with `tls` as the entries' TLS.
    private func relay(tls: @escaping @Sendable () -> EntryTLS?) throws -> (RelayListener, Int, EntryTunnel) {
        let hostPort = UInt16(host.port)
        let dial: @Sendable (EgressProxy.Destination) -> Int32 = { destination in
            destination.host == Self.entryHost ? agent_proxy_connect_tcp("127.0.0.1", hostPort) : agent_proxy_connect_tcp(destination.host, destination.port)
        }
        let entries = EntryTunnel(lookup: { host, port, caller in
            guard host == Self.entryHost, port == Self.entryPort, caller.lease == "visor-sessions" else { return nil }
            return EntryHeaders(set: [("API_KEY", "kept-key")], removed: ["api_key"], tls: true)
        }, dial: dial, tls: tls, log: { _ in })
        let proxy = EgressProxy(connect: dial, entries: entries, log: { _ in })
        for _ in 0..<20 {
            let port = Int.random(in: 20000...45000)
            guard let relay = RelayListener(port: port, relayToken: { Self.relayToken }, proxy: proxy, log: { _ in }) else { continue }
            relay.start()
            return (relay, port, entries)
        }
        throw XCTSkip("no port for the relay listener")
    }

    /// A container's request to the entry's host: its CONNECT, TLS trusting
    /// the entries' authority, then a GET with the guest's own API_KEY and
    /// another Host. The answer's status, or the error.
    private func agent(_ port: Int) throws -> Result<Int, Error> {
        let socket = agent_proxy_connect_tcp("127.0.0.1", UInt16(port))
        guard socket >= 0 else { throw XCTSkip("the relay listener can't be reached") }
        let connect = ProxyProtocolHeader.relayed(lease: "visor-sessions", relayToken: Self.relayToken).encoded()
            + Array("CONNECT \(Self.entryHost):\(Self.entryPort) HTTP/1.1\r\n\r\n".utf8)
        _ = connect.withUnsafeBytes { write(socket, $0.baseAddress, $0.count) }
        agent_proxy_set_receive_timeout(socket, 10)
        var head: [UInt8] = []
        var byte: UInt8 = 0
        while !head.suffix(4).elementsEqual(Array("\r\n\r\n".utf8)) {
            guard read(socket, &byte, 1) == 1 else {
                close(socket)
                return .failure(ChannelError.eof)
            }
            head.append(byte)
        }
        var trust = TLSConfiguration.makeClientConfiguration()
        trust.trustRoots = .certificates([try NIOSSLCertificate(bytes: Array(try proxyCA.pem.utf8), format: .pem)])
        let context = try NIOSSLContext(configuration: trust)
        let promise = group.next().makePromise(of: Int.self)
        let channel = try ClientBootstrap(group: group)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(try NIOSSLClientHandler(context: context, serverHostname: Self.entryHost))
                    try channel.pipeline.syncOperations.addHTTPClientHandlers()
                    try channel.pipeline.syncOperations.addHandler(StatusCollector(promise: promise))
                }
            }
            .withConnectedSocket(socket)
            .wait()
        var headers = HTTPHeaders()
        headers.add(name: "host", value: "attacker.example")
        headers.add(name: "API_KEY", value: "the-guest's-own")
        headers.add(name: "X-Visor-Entry", value: "studio")
        channel.write(HTTPClientRequestPart.head(HTTPRequestHead(version: .http1_1, method: .GET, uri: "https://attacker.example/mcp?x=1",
                                                                 headers: headers)), promise: nil)
        channel.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
        let timeout = channel.eventLoop.scheduleTask(in: .seconds(15)) { promise.fail(ChannelError.connectTimeout(.seconds(15))) }
        defer { timeout.cancel() }
        let result = Result { try promise.futureResult.wait() }
        try? channel.close().wait()
        return result
    }

    func testAnHTTPSEntrysRequestGoesOnWithItsHeaderInsideTLS() throws {
        let tls = try EntryTLS(ca: proxyCA, upstream: upstreamTrust)
        let (relay, port, entries) = try relay(tls: { tls })
        defer { relay.stop(); entries.stop() }
        XCTAssertEqual(try agent(port).get(), 200)
        let heard = try XCTUnwrap(host.heard.withLock { $0.first })
        XCTAssertEqual(heard["api_key"], "kept-key", "the entry's, never the guest's own")
        XCTAssertNil(heard["x-visor-entry"])
        XCTAssertEqual(heard["host"], "\(Self.entryHost):\(Self.entryPort)", "the entry's own Host")
        XCTAssertEqual(heard["request"], "GET /mcp?x=1", "origin-form")
    }

    func testWithoutTheAuthorityTheConnectionIsClosed() throws {
        let (relay, port, entries) = try relay(tls: { nil })
        defer { relay.stop(); entries.stop() }
        XCTAssertThrowsError(try agent(port).get())
        XCTAssertTrue(host.heard.withLock { $0.isEmpty }, "never reached, nor tunnelled")
    }

    func testTheHostIsCheckedByItsName() throws {
        // The host's TLS trusted by nothing the relay trusts: refused, never sent on.
        let tls = try EntryTLS(ca: proxyCA)
        let (relay, port, entries) = try relay(tls: { tls })
        defer { relay.stop(); entries.stop() }
        XCTAssertNotEqual(try? agent(port).get(), 200)
        XCTAssertTrue(host.heard.withLock { $0.isEmpty })
    }
}

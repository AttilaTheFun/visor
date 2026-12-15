// An https entry through the relay (docs/agent-proxy-host-rules.md): a
// container's CONNECT to the entry's host opened with a leaf of the entries'
// authority, its request given the entry's header inside that TLS, and the
// host reached over TLS of its own, checked by its name. Without the
// authority the connection is closed, never a plain tunnel; and a plain
// request to an https entry's host never carries its header in the clear.

import CAgentProxyPOSIX
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
@testable import VisorAgentProxy
import XCTest

/// An https host played: it answers each request 200 and keeps its headers.
private final class TLSHost: Sendable {
    let port: Int
    let heard = Locked<[[String: String]]>([])
    private let channel: Channel

    init(ca: AgentProxyCA, host: String, group: EventLoopGroup) throws {
        let (leaf, key) = try ca.leaf(forEntry: host)
        let context = try NIOSSLContext(configuration: .makeServerConfiguration(
            certificateChain: [.certificate(try NIOSSLCertificate(bytes: Array(try leaf.serializeAsPEM().pemString.utf8), format: .pem))],
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(key.pemRepresentation.utf8), format: .pem))))
        let heard = self.heard
        channel = try ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context))
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Keeper(heard: heard))
                }
            }
            .bind(host: "127.0.0.1", port: 0).wait()
        port = channel.localAddress?.port ?? 0
    }

    func stop() { try? channel.close().wait() }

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
                context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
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

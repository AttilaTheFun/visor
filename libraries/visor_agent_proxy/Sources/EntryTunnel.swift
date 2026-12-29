// A container's connection to one of agent-proxy's entries' hosts
// (docs/agent-proxy-host-rules.md): its CONNECT answered, then each request
// in it read as HTTP and sent on to the host with the entry's headers put on
// (the credential, read at that request; the calling agent where the entry
// names a session header): the guest's own of those names, and Visor's mark
// (X-Visor-Entry), taken off. The answer streams back as it comes. The
// headers are asked for at each request, so an entry edited applies to the
// next one. A host with no entry for this container is never handed here.
//
// An https entry's host is opened as GitHub's is: TLS ended here with a leaf
// of the entries' authority (AgentProxyCA.Scope.entries), made only for a host
// that has an entry for this caller at that moment, and the host reached over
// TLS of its own, checked against the system's trust. Without the authority
// (the keychain locked) such a connection is closed, never a plain tunnel.

import CAgentProxyPOSIX
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL

/// The headers an entry puts on a request to `host`:`port` for `caller`, and
/// the names taken off first; nil when no entry is for it.
public struct EntryHeaders: Equatable, Sendable {
    public var set: [(name: String, value: String)]
    public var removed: Set<String>
    /// Whether the entry's url is https: its requests go on inside TLS alone.
    public var tls: Bool
    /// What a read-only entry's requests may be; nil: any request goes on.
    public var reads: EntryReads?
    /// Where on this computer itself its requests go, a read-only entry's
    /// alone: the one address the person gave; nil: where they ask, which is
    /// never this computer.
    public var here: EgressProxy.Destination?

    public init(set: [(name: String, value: String)], removed: Set<String>, tls: Bool = false, reads: EntryReads? = nil,
                here: EgressProxy.Destination? = nil) {
        self.reads = reads
        self.here = reads == nil ? nil : here
        self.set = set
        self.removed = removed
        self.tls = tls
    }

    public static func == (one: EntryHeaders, other: EntryHeaders) -> Bool {
        one.removed == other.removed && one.tls == other.tls && one.reads == other.reads && one.here == other.here
            && one.set.map { "\($0.name)=\($0.value)" } == other.set.map { "\($0.name)=\($0.value)" }
    }

    /// The header that marks a container's MCP entry as Visor's own (ContainerClaudeMCP): always taken off.
    public static let mark = "x-visor-entry"

    /// The names taken off a request.
    var dropped: Set<String> { removed.union([Self.mark]) }

    /// Whether a guest's header goes on: a read-only entry's are the few a read needs.
    func takes(_ name: String) -> Bool { !dropped.contains(name.lowercased()) && (reads == nil || EntryReads.kept.contains(name.lowercased())) }

    /// `given` as it goes on: the removed names (and the mark) taken off, the set ones put on.
    public func applied(to given: HTTPHeaders) -> HTTPHeaders {
        var headers = HTTPHeaders(given.filter { takes($0.name) })
        for header in set { headers.add(name: header.name, value: header.value) }
        return headers
    }
}

/// How the entries' https hosts are opened: the entries' authority, whose
/// leaves the guests are shown, and the TLS the hosts themselves are reached
/// with (the system's trust; a test's stand-in's).
public struct EntryTLS: Sendable {
    public let ca: AgentProxyCA
    let upstream: NIOSSLContext

    public init(ca: AgentProxyCA, upstream: TLSConfiguration = .makeClientConfiguration()) throws {
        self.ca = ca
        self.upstream = try NIOSSLContext(configuration: upstream)
    }
}

public final class EntryTunnel: Sendable {
    /// The headers for a request to `host`:`port` from `caller`, as the
    /// entries say now; nil: not an entry's.
    public typealias Lookup = @Sendable (_ host: String, _ port: Int, _ caller: EgressProxy.Caller) -> EntryHeaders?

    let lookup: Lookup
    /// Whether an entry, with auth or without, is for `host`:`port` and the
    /// caller: its host let through (dialled as listed) where nothing is put on.
    let listed: @Sendable (_ host: String, _ port: Int, _ caller: EgressProxy.Caller) -> Bool
    /// A connection to a destination, by the egress policy (an entry's host
    /// counted as listed: never this computer's own), or -1.
    let dial: @Sendable (EgressProxy.Destination) -> Int32
    let log: @Sendable (String) -> Void
    /// The entries' authority and the hosts' TLS, as they can be had now (nil: not yet).
    let tls: @Sendable () -> EntryTLS?
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
    /// Each https host's TLS context, with its leaf, and when it was made: a
    /// leaf is good for a week and made again after a day.
    private let leaves = Locked<[String: (context: NIOSSLContext, made: Date)]>([:])

    public init(lookup: @escaping Lookup, listed: @escaping @Sendable (String, Int, EgressProxy.Caller) -> Bool = { _, _, _ in false },
                dial: @escaping @Sendable (EgressProxy.Destination) -> Int32,
                tls: @escaping @Sendable () -> EntryTLS? = { nil }, log: @escaping @Sendable (String) -> Void) {
        self.lookup = lookup
        self.listed = listed
        self.dial = dial
        self.tls = tls
        self.log = log
    }

    public func stop() { group.shutdownGracefully { _ in } }

    /// Whether `destination` is an entry's for `caller`.
    public func takes(_ destination: EgressProxy.Destination, caller: EgressProxy.Caller) -> Bool {
        lookup(destination.host.lowercased(), Int(destination.port), caller) != nil
    }

    /// A connection for `destination`'s requests: to the address on this
    /// computer its entry was given, or by the egress policy.
    func connect(_ destination: EgressProxy.Destination, _ entry: EntryHeaders?) -> Int32 {
        guard let here = entry?.here else { return dial(destination) }
        return agent_proxy_connect_tcp(here.host, here.port)
    }

    /// Whether `destination` is let through for `caller` by an entry (one
    /// with no auth among them): reached as an `egressAllow` one is.
    public func lists(_ destination: EgressProxy.Destination, caller: EgressProxy.Caller) -> Bool {
        listed(destination.host.lowercased(), Int(destination.port), caller)
    }

    /// The client's stream, its CONNECT answered: its requests, each sent on
    /// with the entry's headers. Returns once the stream has closed.
    public func adopt(_ client: Int32, destination: EgressProxy.Destination, caller: EgressProxy.Caller) {
        let tunnel = self
        let host = destination.host.lowercased()
        // Its entry now: gone since it was taken, the connection goes.
        guard let entry = lookup(host, Int(destination.port), caller) else {
            log("\(caller.session) \(host):\(destination.port): its entry has gone")
            close(client)
            return
        }
        let opened: (server: NIOSSLContext, upstream: NIOSSLContext)?
        if entry.tls {
            do {
                opened = try open(host)
            } catch {
                log("\(caller.session) \(host):\(destination.port): an https entry's host can't be opened (\(error)): closed")
                close(client)
                return
            }
        } else {
            opened = nil
        }
        let channel: Channel
        do {
            channel = try ClientBootstrap(group: group)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        let operations = channel.pipeline.syncOperations
                        if let opened { try operations.addHandler(NIOSSLServerHandler(context: opened.server)) }
                        try operations.configureHTTPServerPipeline(withErrorHandling: true)
                        try operations.addHandler(RequestHandler(tunnel: tunnel, destination: destination, caller: caller, entry: entry,
                                                                 upstreamTLS: opened?.upstream))
                    }
                }
                .withConnectedSocket(client)
                .wait()
        } catch {
            log("\(caller.session) \(destination.host):\(destination.port): the entry's tunnel wasn't taken: \(error)")
            return
        }
        try? channel.closeFuture.wait()
    }

    /// The TLS `host` is shown (a leaf of the entries' authority, made only
    /// here, for a host the relay has just found an https entry for) and the
    /// TLS it is reached with.
    private func open(_ host: String) throws -> (server: NIOSSLContext, upstream: NIOSSLContext) {
        guard let tls = tls() else { throw EntryTunnelError.unreachable("the entries' authority can't be had yet") }
        if let held = leaves.withLock({ $0[host] }), Date().timeIntervalSince(held.made) < 24 * 3600 { return (held.context, tls.upstream) }
        let (leaf, key) = try tls.ca.leaf(forEntry: host)
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(try NIOSSLCertificate(bytes: Array(try leaf.serializeAsPEM().pemString.utf8), format: .pem)),
                               .certificate(try NIOSSLCertificate(bytes: Array(try tls.ca.pem.utf8), format: .pem))],
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(key.pemRepresentation.utf8), format: .pem)))
        configuration.applicationProtocols = ["http/1.1"]
        let made = try NIOSSLContext(configuration: configuration)
        leaves.withLock { $0[host] = (made, Date()) }
        return (made, tls.upstream)
    }

    final class RequestHandler: ChannelInboundHandler {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart

        enum Phase { case idle, connecting, forwarding }

        let tunnel: EntryTunnel
        let destination: EgressProxy.Destination
        let caller: EgressProxy.Caller
        /// The host's own TLS, for an https entry's; nil: plain HTTP.
        let upstreamTLS: NIOSSLContext?
        /// The entry as the connection was opened for it.
        let entry: EntryHeaders
        private var phase = Phase.idle
        private var waiting: [HTTPServerRequestPart] = []
        private var upstream: Channel?
        /// A request refused here (a read-only entry's): the rest of it is dropped.
        private var refusing = false
        /// The connection closes after the answer: its client asked for that, or its entry has changed.
        private var closing = false

        init(tunnel: EntryTunnel, destination: EgressProxy.Destination, caller: EgressProxy.Caller, entry: EntryHeaders,
             upstreamTLS: NIOSSLContext? = nil) {
            self.entry = entry
            self.tunnel = tunnel
            self.destination = destination
            self.caller = caller
            self.upstreamTLS = upstreamTLS
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let part = unwrapInboundIn(data)
            switch part {
            case .head(let given):
                var head = given
                // The entry as it is now; taken away meanwhile (or no longer of this connection's kind), the request goes on as it came.
                let headers = tunnel.lookup(destination.host.lowercased(), Int(destination.port), caller)
                    .flatMap { $0.tls == (upstreamTLS != nil) ? $0 : nil }
                head.headers = headers?.applied(to: given.headers) ?? given.headers
                // To the entry's own host alone: its target origin-form, its Host the entry's (never one
                // the guest names, which could steer the credential to another site on the same address).
                head.uri = Self.originForm(given.uri)
                head.headers.replaceOrAdd(name: "host", value: hostHeader(entry.here ?? destination))
                // A read-only entry's connection is never anything else's: its entry gone or no longer the same place, no request goes on.
                if entry.reads != nil, headers?.reads == nil || headers?.here != entry.here {
                    return refuse(context, given, 403, "Its entry has changed: connect again.", close: true)
                }
                if let refusal = headers?.reads?.refusal(given.method.rawValue, head.uri, given.headers.map { ($0.name, $0.value) }) {
                    return refuse(context, given, refusal.status, refusal.why)
                }
                // (Its own word on the connection isn't sent on: it could name the entry's header, to be taken off.)
                if headers?.reads != nil, !given.isKeepAlive { head.headers.replaceOrAdd(name: "connection", value: "close") }
                tunnel.log("\(caller.session) \(given.method.rawValue) \(destination.host):\(destination.port)\(Self.template(head.uri)) "
                    + (headers == nil ? "forwarded (its entry gone)" : "forwarded with its entry's headers"))
                // One already on its way to being sent: this after it, in order.
                if phase == .connecting {
                    waiting.append(.head(head))
                    return
                }
                send(context, head)
            case .body(let buffer):
                if refusing { return }
                switch phase {
                case .connecting: waiting.append(part)
                // Answered before its body ended (idle again): the rest still goes on, never dropped.
                case .forwarding, .idle: upstream?.writeAndFlush(HTTPClientRequestPart.body(.byteBuffer(buffer)), promise: nil)
                }
            case .end:
                if refusing {
                    refusing = false
                    if closing { context.close(promise: nil) }
                    return
                }
                switch phase {
                case .connecting: waiting.append(part)
                case .forwarding, .idle: upstream?.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
                }
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            waiting = []
            upstream?.close(promise: nil)
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            upstream?.close(promise: nil)
            context.close(promise: nil)
        }

        /// The request answered here, in its turn (the pipeline hands one on once the one before has its answer).
        private func refuse(_ context: ChannelHandlerContext, _ given: HTTPRequestHead, _ status: Int, _ why: String,
                            close: Bool = false) {
            refusing = true
            closing = close || !given.isKeepAlive
            tunnel.log("\(caller.session) \(given.method.rawValue) \(destination.host):\(destination.port) refused (\(status)): \(why)")
            let body = ByteBuffer(string: why + "\n")
            var headers = HTTPHeaders([("content-type", "text/plain"), ("content-length", String(body.readableBytes))])
            if closing { headers.add(name: "connection", value: "close") }
            if status == 405 { headers.add(name: "allow", value: "GET, HEAD") }
            context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .init(statusCode: status), headers: headers))), promise: nil)
            if given.method != .HEAD { context.write(wrapOutboundOut(.body(.byteBuffer(body))), promise: nil) }
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        }

        /// `head` sent once the host's connection is made, then what came meanwhile.
        private func send(_ context: ChannelHandlerContext, _ head: HTTPRequestHead) {
            phase = .connecting
            _ = context.channel.setOption(ChannelOptions.autoRead, value: false)
            let handler = NIOLoopBound(self, eventLoop: context.eventLoop)
            let bound = NIOLoopBound(context, eventLoop: context.eventLoop)
            connect(context).whenComplete { result in
                let context = bound.value
                let handled = handler.value
                guard handled.phase == .connecting else {
                    if case .success(let channel) = result { channel.close(promise: nil) }
                    return
                }
                switch result {
                case .failure(let error):
                    handled.waiting = []
                    handled.tunnel.log("\(handled.caller.session) \(handled.destination.host):\(handled.destination.port) can't be reached: \(error)")
                    var headers = HTTPHeaders()
                    headers.add(name: "content-length", value: "0")
                    headers.add(name: "connection", value: "close")
                    context.write(handled.wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .badGateway, headers: headers))), promise: nil)
                    context.writeAndFlush(handled.wrapOutboundOut(.end(nil))).whenComplete { _ in context.close(promise: nil) }
                case .success(let channel):
                    channel.write(HTTPClientRequestPart.head(head), promise: nil)
                    for part in handled.waiting {
                        switch part {
                        case .body(let buffer): channel.write(HTTPClientRequestPart.body(.byteBuffer(buffer)), promise: nil)
                        case .end: channel.write(HTTPClientRequestPart.end(nil), promise: nil)
                        case .head(let next): channel.write(HTTPClientRequestPart.head(next), promise: nil)
                        }
                    }
                    handled.waiting = []
                    handled.phase = .forwarding
                    channel.flush()
                    _ = context.channel.setOption(ChannelOptions.autoRead, value: true)
                }
            }
        }

        /// The host's connection, made once for this client's requests: dialled
        /// by the egress policy off the event loop, then taken by NIO.
        private func connect(_ context: ChannelHandlerContext) -> EventLoopFuture<Channel> {
            if let upstream, upstream.isActive { return context.eventLoop.makeSucceededFuture(upstream) }
            let client = context.channel
            let handler = NIOLoopBound(self, eventLoop: context.eventLoop)
            let eventLoop = context.eventLoop
            let promise = eventLoop.makePromise(of: Channel.self)
            let tunnel = tunnel, entry = entry, destination = destination, upstreamTLS = upstreamTLS
            DispatchQueue.global().async {
                let socket = tunnel.connect(destination, entry)
                guard socket >= 0 else {
                    promise.fail(EntryTunnelError.unreachable(errno == EACCES ? "refused: this computer's own" : "can't be reached"))
                    return
                }
                ClientBootstrap(group: eventLoop)
                    .channelInitializer { channel in
                        channel.eventLoop.makeCompletedFuture {
                            let operations = channel.pipeline.syncOperations
                            // An https entry's host: its own TLS, checked as the system checks it, by its name.
                            if let upstreamTLS {
                                try operations.addHandler(try ServerNameCheck.handler(context: upstreamTLS, host: destination.host))
                            }
                            try operations.addHTTPClientHandlers()
                            try operations.addHandler(UpstreamHandler(client: client, request: handler))
                        }
                    }
                    .withConnectedSocket(socket)
                    .cascade(to: promise)
            }
            return promise.futureResult.map { channel in
                handler.value.upstream = channel
                return channel
            }
        }

        /// The answer has ended: the next request may come.
        func responded() { phase = .idle }

        func hostHeader(_ destination: EgressProxy.Destination) -> String {
            let host = destination.host.contains(":") && !destination.host.hasPrefix("[") ? "[\(destination.host)]" : destination.host
            return destination.port == (upstreamTLS != nil ? 443 : 80) ? host : "\(host):\(destination.port)"
        }

        /// A request target as origin-form (`/path?query`): an absolute-form
        /// one's path and query; anything else that isn't a path, `/`.
        static func originForm(_ uri: String) -> String {
            // `//host/…` would read as another authority: one slash alone.
            if uri.hasPrefix("//") { return "/" + uri.drop(while: { $0 == "/" }) }
            if uri.hasPrefix("/") { return uri }
            guard let parts = URLComponents(string: uri), parts.scheme != nil else { return "/" }
            let raw = parts.percentEncodedPath
            let path = raw.isEmpty ? "/" : "/" + raw.drop(while: { $0 == "/" })
            return parts.percentEncodedQuery.map { path + "?" + $0 } ?? path
        }

        static func template(_ uri: String) -> String {
            uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? uri
        }
    }

    /// The host's answer, back to the client as it streams.
    final class UpstreamHandler: ChannelInboundHandler {
        typealias InboundIn = HTTPClientResponsePart

        let client: Channel
        let request: NIOLoopBound<RequestHandler>

        init(client: Channel, request: NIOLoopBound<RequestHandler>) {
            self.client = client
            self.request = request
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case .head(let head):
                client.writeAndFlush(HTTPServerResponsePart.head(head), promise: nil)
            case .body(let buffer):
                client.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
            case .end(let trailers):
                client.writeAndFlush(HTTPServerResponsePart.end(trailers), promise: nil)
                request.value.responded()
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            client.close(promise: nil)
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            context.close(promise: nil)
        }
    }
}

enum EntryTunnelError: Error, CustomStringConvertible {
    case unreachable(String)

    var description: String {
        switch self { case .unreachable(let why): why }
    }
}

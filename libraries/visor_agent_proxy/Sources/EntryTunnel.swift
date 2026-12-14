// A container's connection to one of agent-proxy's entries' http hosts
// (docs/agent-proxy-host-rules.md): its CONNECT answered, then each request
// in it read as HTTP and sent on to the host with the entry's headers put on
// (the credential, read at that request; the calling agent where the entry
// names a session header): the guest's own of those names, and Visor's mark
// (X-Visor-Entry), taken off. The answer streams back as it comes. The
// headers are asked for at each request, so an entry edited applies to the
// next one. A host with no entry for this container is never handed here.

import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix

/// The headers an entry puts on a request to `host`:`port` for `caller`, and
/// the names taken off first; nil when no entry is for it.
public struct EntryHeaders: Equatable, Sendable {
    public var set: [(name: String, value: String)]
    public var removed: Set<String>

    public init(set: [(name: String, value: String)], removed: Set<String>) {
        self.set = set
        self.removed = removed
    }

    public static func == (one: EntryHeaders, other: EntryHeaders) -> Bool {
        one.removed == other.removed && one.set.map { "\($0.name)=\($0.value)" } == other.set.map { "\($0.name)=\($0.value)" }
    }

    /// The header that marks a container's MCP entry as Visor's own (ContainerClaudeMCP): always taken off.
    public static let mark = "x-visor-entry"

    /// `given` as it goes on: the removed names (and the mark) taken off, the set ones put on.
    public func applied(to given: HTTPHeaders) -> HTTPHeaders {
        var headers = given
        for name in removed.union([Self.mark]) { headers.remove(name: name) }
        for header in set { headers.add(name: header.name, value: header.value) }
        return headers
    }
}

public final class EntryTunnel: Sendable {
    /// The headers for a request to `host`:`port` from `caller`, as the
    /// entries say now; nil: not an entry's.
    public typealias Lookup = @Sendable (_ host: String, _ port: Int, _ caller: EgressProxy.Caller) -> EntryHeaders?

    let lookup: Lookup
    /// A connection to a destination, by the egress policy (an entry's host
    /// counted as listed: never this computer's own), or -1.
    let dial: @Sendable (EgressProxy.Destination) -> Int32
    let log: @Sendable (String) -> Void
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)

    public init(lookup: @escaping Lookup, dial: @escaping @Sendable (EgressProxy.Destination) -> Int32, log: @escaping @Sendable (String) -> Void) {
        self.lookup = lookup
        self.dial = dial
        self.log = log
    }

    public func stop() { group.shutdownGracefully { _ in } }

    /// Whether `destination` is an entry's for `caller`.
    public func takes(_ destination: EgressProxy.Destination, caller: EgressProxy.Caller) -> Bool {
        lookup(destination.host.lowercased(), Int(destination.port), caller) != nil
    }

    /// The client's stream, its CONNECT answered: its requests, each sent on
    /// with the entry's headers. Returns once the stream has closed.
    public func adopt(_ client: Int32, destination: EgressProxy.Destination, caller: EgressProxy.Caller) {
        let tunnel = self
        let channel: Channel
        do {
            channel = try ClientBootstrap(group: group)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        let operations = channel.pipeline.syncOperations
                        try operations.configureHTTPServerPipeline(withErrorHandling: true)
                        try operations.addHandler(RequestHandler(tunnel: tunnel, destination: destination, caller: caller))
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

    final class RequestHandler: ChannelInboundHandler {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart

        enum Phase { case idle, connecting, forwarding }

        let tunnel: EntryTunnel
        let destination: EgressProxy.Destination
        let caller: EgressProxy.Caller
        private var phase = Phase.idle
        private var waiting: [HTTPServerRequestPart] = []
        private var upstream: Channel?

        init(tunnel: EntryTunnel, destination: EgressProxy.Destination, caller: EgressProxy.Caller) {
            self.tunnel = tunnel
            self.destination = destination
            self.caller = caller
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let part = unwrapInboundIn(data)
            switch part {
            case .head(let given):
                var head = given
                // The entry as it is now; taken away meanwhile, the request goes on as it came.
                let headers = tunnel.lookup(destination.host.lowercased(), Int(destination.port), caller)
                head.headers = headers?.applied(to: given.headers) ?? given.headers
                // To the entry's own host alone: its target origin-form, its Host the entry's (never one
                // the guest names, which could steer the credential to another site on the same address).
                head.uri = Self.originForm(given.uri)
                head.headers.replaceOrAdd(name: "host", value: Self.hostHeader(destination))
                tunnel.log("\(caller.session) \(given.method.rawValue) \(destination.host):\(destination.port)\(Self.template(head.uri)) "
                    + (headers == nil ? "forwarded (its entry gone)" : "forwarded with its entry's headers"))
                // One already on its way to being sent: this after it, in order.
                if phase == .connecting {
                    waiting.append(.head(head))
                    return
                }
                send(context, head)
            case .body(let buffer):
                switch phase {
                case .connecting: waiting.append(part)
                // Answered before its body ended (idle again): the rest still goes on, never dropped.
                case .forwarding, .idle: upstream?.writeAndFlush(HTTPClientRequestPart.body(.byteBuffer(buffer)), promise: nil)
                }
            case .end:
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
            let dial = tunnel.dial, destination = destination
            DispatchQueue.global().async {
                let socket = dial(destination)
                guard socket >= 0 else {
                    promise.fail(EntryTunnelError.unreachable(errno == EACCES ? "refused: this computer's own" : "can't be reached"))
                    return
                }
                ClientBootstrap(group: eventLoop)
                    .channelInitializer { channel in
                        channel.eventLoop.makeCompletedFuture {
                            let operations = channel.pipeline.syncOperations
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

        static func hostHeader(_ destination: EgressProxy.Destination) -> String {
            destination.port == 80 ? destination.host : "\(destination.host):\(destination.port)"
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

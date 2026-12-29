// The MCP pass-through's way to an https server. The pass-through reads and
// writes plain sockets; this opens TLS over one it has connected, checked
// against the system's trust by the server's name (or its IP address, where
// that is how it's given), and gives back a plain
// socket joined to it: what's written there goes on inside TLS, and the
// answer comes back as it's read. Either end closing closes the other.

import CAgentProxyPOSIX
import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import NIOTLS

public final class UpstreamTLS: Sendable {
    private let context: NIOSSLContext
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    /// How long the server may take to agree on TLS.
    private let within: TimeAmount

    /// `configuration`: the system's trust unless said (a test's stand-in's).
    public init(_ configuration: TLSConfiguration = .makeClientConfiguration(), within: TimeAmount = .seconds(15)) throws {
        context = try NIOSSLContext(configuration: configuration)
        self.within = within
    }

    public func stop() { group.shutdownGracefully { _ in } }

    /// A plain socket joined to `host` inside TLS over `connected`, which is
    /// this one's from here on, closed with it; or why there's none. Waits, so
    /// never called on an event loop.
    func open(_ connected: Int32, host: String) -> (socket: Int32?, why: String) {
        var pair: [Int32] = [-1, -1]
        guard agent_proxy_joined_sockets(&pair) == 0 else {
            let why = String(cString: strerror(errno))
            close(connected)
            return (nil, why)
        }
        let loop = group.next()
        let agreed = loop.makePromise(of: Void.self)
        let context = context
        // An IP address can't be named in TLS: with no name, the certificate
        // must be for the address the socket is connected to.
        let address = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        let name = (try? SocketAddress(ipAddress: address, port: 0)) == nil ? host : nil
        // Whose each socket is to close: ours until NIO has a channel on it
        // (its initializer ran), the channel's alone from then on. Closed
        // by both, its number may be another connection's by the second.
        let farTaken = Locked(false), nearTaken = Locked(false)
        let far: Channel
        do {
            far = try ClientBootstrap(group: loop).channelInitializer { channel in
                farTaken.withLock { $0 = true }
                return channel.eventLoop.makeCompletedFuture {
                    let operations = channel.pipeline.syncOperations
                    try operations.addHandler(try NIOSSLClientHandler(context: context, serverHostname: name))
                    try operations.addHandler(Agreement(agreed))
                }
            }.withConnectedSocket(connected).wait()
        } catch {
            agreed.fail(error)
            if !farTaken.withLock({ $0 }) { close(connected) }
            close(pair[0])
            close(pair[1])
            return (nil, Self.words(error, host: host))
        }
        let late = loop.scheduleTask(in: within) { agreed.fail(ChannelError.connectTimeout(.seconds(0))) }
        var near: Channel?
        do {
            try agreed.futureResult.wait()
            late.cancel()
            let joined = try ClientBootstrap(group: loop).channelOption(ChannelOptions.autoRead, value: false).channelInitializer { channel in
                nearTaken.withLock { $0 = true }
                return channel.eventLoop.makeSucceededVoidFuture()
            }.withConnectedSocket(pair[1]).wait()
            near = joined
            try loop.submit {
                try joined.pipeline.syncOperations.addHandler(Joint(to: far))
                try far.pipeline.syncOperations.addHandler(Joint(to: joined))
                joined.setOption(ChannelOptions.autoRead, value: true).whenFailure { _ in joined.close(promise: nil) }
                // The far end gone meanwhile: the near one is not left waiting on it.
                if !far.isActive { joined.close(promise: nil) }
            }.wait()
            return (pair[0], "")
        } catch {
            late.cancel()
            far.close(promise: nil)
            close(pair[0])
            if let near { near.close(promise: nil) } else if !nearTaken.withLock({ $0 }) { close(pair[1]) }
            return (nil, Self.words(error, host: host))
        }
    }

    /// Why TLS wasn't agreed on, for a person.
    static func words(_ error: Error, host: String) -> String {
        switch error {
        case ChannelError.connectTimeout: "it didn't agree on TLS in time"
        case is NIOSSLExtraError, is BoringSSLError, NIOSSLError.handshakeFailed: "its certificate isn't one this computer trusts for \(host), or it doesn't speak TLS"
        case ChannelError.eof, ChannelError.ioOnClosedChannel, ChannelError.alreadyClosed: "it closed the connection"
        default: "TLS failed (\(error))"
        }
    }

    /// Says when the handshake is done, or that it failed.
    private final class Agreement: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        private let agreed: EventLoopPromise<Void>

        init(_ agreed: EventLoopPromise<Void>) { self.agreed = agreed }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            if case TLSUserEvent.handshakeCompleted? = event as? TLSUserEvent { agreed.succeed(()) }
            context.fireUserInboundEventTriggered(event)
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            agreed.fail(error)
            context.close(promise: nil)
        }

        func channelInactive(context: ChannelHandlerContext) {
            agreed.fail(ChannelError.eof)
            context.fireChannelInactive()
        }
    }

    /// One end's bytes given to the other, no faster than it takes them.
    private final class Joint: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        private let other: Channel

        init(to other: Channel) { self.other = other }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            other.writeAndFlush(unwrapInboundIn(data), promise: nil)
        }

        func channelWritabilityChanged(context: ChannelHandlerContext) {
            other.setOption(ChannelOptions.autoRead, value: context.channel.isWritable).whenFailure { _ in }
        }

        func channelInactive(context: ChannelHandlerContext) {
            // What it was given last goes out first.
            let other = other
            other.writeAndFlush(ByteBuffer()).whenComplete { _ in other.close(promise: nil) }
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
    }
}

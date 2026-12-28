import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL

// One stream's requests to OpenRouter, one at a time (the HTTP server
// pipeline holds the next until an answer has ended). Each has a connection
// of its own there, closed with its answer. While that is made the client's
// stream isn't read, and what came already is kept, in order. A request
// refused here is answered at once, and what's left of it is read and left.

extension OpenRouterGateway {
    /// The most of a held answer read; one longer is cut there.
    static let heldAnswer = 64 * 1024
    /// How long a client's stream may be quiet between requests.
    static let idleTimeout = TimeAmount.seconds(60)

    final class RequestHandler: ChannelInboundHandler {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart

        enum Phase {
            /// `collecting`: a request that runs a model, read whole before
            /// it goes on (OpenRouterPrivacy).
            case idle, collecting, connecting, forwarding, answered
        }

        /// A request as it goes on.
        struct Sent {
            var head: HTTPRequestHead
            let key: String
            let path: String
            let showsKey: Bool
        }

        let gateway: OpenRouterGateway
        let caller: EgressProxy.Caller
        private var phase = Phase.idle { didSet { rest() } }
        /// The stream's close, unless a request comes first.
        private var resting: Scheduled<Void>?
        private var waiting: [HTTPClientRequestPart] = []
        /// The request being read whole: as it goes on, and its body so far.
        private var collected: (sent: Sent, body: [UInt8])?
        /// Whether the request has come whole, and its answer gone whole.
        private var ended = false
        private var responded = false
        private(set) var upstream: Channel?
        private var context: ChannelHandlerContext?

        init(gateway: OpenRouterGateway, caller: EgressProxy.Caller) {
            self.gateway = gateway
            self.caller = caller
        }

        func handlerAdded(context: ChannelHandlerContext) {
            self.context = context
            rest()
        }

        func handlerRemoved(context: ChannelHandlerContext) {
            resting?.cancel()
            self.context = nil
        }

        private func rest() {
            resting?.cancel()
            resting = nil
            guard phase == .idle, let channel = context?.channel else { return }
            resting = channel.eventLoop.scheduleTask(in: OpenRouterGateway.idleTimeout) { channel.close(promise: nil) }
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case .head(let head):
                waiting = []
                collected = nil
                ended = false
                responded = false
                begin(context, head)
            case .body(let buffer):
                if phase == .collecting { collect(buffer) } else { pass(.body(.byteBuffer(buffer))) }
            case .end:
                ended = true
                if phase == .collecting { collectedWhole(context) }
                pass(.end(nil))
                settle()
            }
        }

        private func pass(_ part: HTTPClientRequestPart) {
            switch phase {
            case .connecting: waiting.append(part)
            case .forwarding: upstream?.writeAndFlush(part, promise: nil)
            case .idle, .collecting, .answered: break
            }
        }

        private func collect(_ buffer: ByteBuffer) {
            guard let sent = collected?.sent else { return }
            collected?.body += buffer.readableBytesView
            guard let length = collected?.body.count, length > OpenRouterPrivacy.longest else { return }
            collected = nil
            refuse(sent.head, OpenRouterPrivacy.tooLong.status, OpenRouterPrivacy.tooLong.words, why: "too long")
        }

        /// A request that runs a model, whole: sent on with what it says of
        /// the providers it may run at.
        private func collectedWhole(_ context: ChannelHandlerContext) {
            guard let whole = collected else { return }
            var sent = whole.sent
            collected = nil
            switch OpenRouterPrivacy.asked(whole.body, encoding: sent.head.headers.first(name: "content-encoding")) {
            case .failure(let refusal):
                refuse(sent.head, refusal.status, refusal.words, why: "\(refusal.status.code)")
            case .success(let asked):
                for name in ["transfer-encoding", "expect"] { sent.head.headers.remove(name: name) }
                sent.head.headers.replaceOrAdd(name: "content-length", value: "\(asked.count)")
                waiting = [.body(.byteBuffer(ByteBuffer(bytes: asked)))]
                forward(context, sent)
            }
        }

        /// The next request may come once this one has come and been
        /// answered whole.
        private func settle() {
            if ended, responded { phase = .idle }
        }

        func channelInactive(context: ChannelHandlerContext) {
            phase = .answered
            waiting = []
            collected = nil
            upstream?.close(promise: nil)
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            upstream?.close(promise: nil)
            context.close(promise: nil)
        }

        /// The request sent on with the key, or refused.
        private func begin(_ context: ChannelHandlerContext, _ head: HTTPRequestHead) {
            guard let (path, showsKey) = OpenRouterGateway.allowed(head) else {
                return refuse(head, .forbidden, "Visor passes on only what running a model needs, not \(head.method.rawValue) \(OpenRouterGateway.path(of: head.uri)).",
                              why: "not on its list")
            }
            let key: String
            switch gateway.credential.key(showsKey) {
            case .success(let kept): key = kept
            case .failure(let why):
                return refuse(head, why.later ? .serviceUnavailable : .unauthorized, why.description, why: why.description)
            }
            var outgoing = HTTPRequestHead(version: .http1_1, method: head.method, uri: head.uri)
            outgoing.headers = OpenRouterGateway.outgoing(head.headers, key: key)
            let sent = Sent(head: outgoing, key: key, path: path, showsKey: showsKey)
            if OpenRouterPrivacy.paths.contains(path) {
                collected = (sent, [])
                phase = .collecting
            } else {
                forward(context, sent)
            }
        }

        private func forward(_ context: ChannelHandlerContext, _ sent: Sent) {
            phase = .connecting
            _ = context.channel.setOption(ChannelOptions.autoRead, value: false)
            let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
            let outgoing = sent.head
            let answers = UpstreamHandler(client: context.channel, request: bound, key: sent.key, path: sent.path, showsKey: sent.showsKey)
            connect(context, answers).whenComplete { result in
                bound.value.connected(result, outgoing)
            }
        }

        private func connected(_ result: Result<Channel, Error>, _ head: HTTPRequestHead) {
            guard phase == .connecting, let context else {
                // The client gone meanwhile.
                if case .success(let channel) = result { channel.close(promise: nil) }
                return
            }
            _ = context.channel.setOption(ChannelOptions.autoRead, value: true)
            switch result {
            case .failure(let error):
                gateway.log("\(caller.session) openrouter: \(OpenRouterGateway.host) can't be reached: \(error)")
                gateway.record(caller, head, .unreachable)
                waiting = []
                phase = .answered
                answer(OpenRouterGateway.said(.badGateway, "Visor couldn't reach openrouter.ai."))
            case .success(let channel):
                gateway.log("\(caller.session) openrouter: \(head.method.rawValue) \(OpenRouterGateway.path(of: head.uri)) forwarded")
                gateway.record(caller, head, .forwarded)
                upstream = channel
                phase = .forwarding
                channel.write(HTTPClientRequestPart.head(head), promise: nil)
                for part in waiting { channel.write(part, promise: nil) }
                waiting = []
                channel.flush()
            }
        }

        private func refuse(_ head: HTTPRequestHead, _ status: HTTPResponseStatus, _ message: String, why: String) {
            gateway.log("\(caller.session) openrouter: \(head.method.rawValue) \(GitHubGate.pathClass(head.uri)) refused: \(why)")
            gateway.record(caller, head, .refused)
            phase = .answered
            answer(OpenRouterGateway.said(status, message))
        }

        /// An answer of the gateway's own, whole.
        func answer(_ answer: (HTTPResponseHead, [UInt8])) {
            guard let context else { return }
            context.write(wrapOutboundOut(.head(answer.0)), promise: nil)
            context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(bytes: answer.1)))), promise: nil)
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
            answeredWhole()
        }

        /// The answer has ended: the rest of the request, if any, is left.
        func answeredWhole() {
            responded = true
            upstream = nil
            phase = .answered
            settle()
        }

        private func connect(_ context: ChannelHandlerContext, _ answers: UpstreamHandler) -> EventLoopFuture<Channel> {
            let tls = gateway.upstreamContext
            let answers = NIOLoopBound(answers, eventLoop: context.eventLoop)
            return ClientBootstrap(group: context.eventLoop)
                .connectTimeout(.seconds(20))
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        let operations = channel.pipeline.syncOperations
                        try operations.addHandler(try NIOSSLClientHandler(context: tls, serverHostname: OpenRouterGateway.host))
                        try operations.addHTTPClientHandlers()
                        try operations.addHandler(answers.value)
                    }
                }
                .connect(host: gateway.upstream.address.host, port: gateway.upstream.address.port)
        }
    }

    /// OpenRouter's answer to one request, back to the client as it streams.
    final class UpstreamHandler: ChannelInboundHandler {
        typealias InboundIn = HTTPClientResponsePart

        private let client: Channel
        private let request: NIOLoopBound<RequestHandler>
        private let key: String
        private let path: String
        private let showsKey: Bool
        /// A held answer, its body so far beside it.
        private var held: HTTPResponseHead?
        private var body: [UInt8] = []
        /// An error's body, the key masked in it; nil for a model's answer.
        private var scrubber: GitHubInterceptor.Scrubber?
        private var done = false

        init(client: Channel, request: NIOLoopBound<RequestHandler>, key: String, path: String, showsKey: Bool) {
            self.client = client
            self.request = request
            self.key = key
            self.path = path
            self.showsKey = showsKey
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case .head(let head):
                // 100 Continue and the like: the answer is still to come.
                guard head.status.code >= 200 else { return }
                if head.status == .unauthorized {
                    request.value.gateway.credential.answered(key, false)
                } else if showsKey, head.status.code < 500 {
                    request.value.gateway.credential.answered(key, true)
                }
                if OpenRouterGateway.isHeld(head.status, path: path) {
                    held = head
                    return
                }
                if head.status.code >= 300 { scrubber = GitHubInterceptor.Scrubber(token: key) }
                var passed = HTTPResponseHead(version: .http1_1, status: head.status)
                passed.headers = OpenRouterGateway.returned(head.headers, key: key)
                client.writeAndFlush(HTTPServerResponsePart.head(passed), promise: nil)
            case .body(let buffer):
                if held != nil {
                    body += buffer.readableBytesView.prefix(OpenRouterGateway.heldAnswer - body.count)
                    return
                }
                write(scrubber == nil ? buffer : ByteBuffer(bytes: scrubber?.pass(Array(buffer.readableBytesView)) ?? []))
            case .end:
                done = true
                if let held {
                    request.value.answer(OpenRouterGateway.held(held, body: body, key: key))
                } else {
                    if let rest = scrubber?.finish() { write(ByteBuffer(bytes: rest)) }
                    client.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
                    request.value.answeredWhole()
                }
                context.close(promise: nil)
            }
        }

        private func write(_ buffer: ByteBuffer) {
            guard buffer.readableBytes > 0 else { return }
            client.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
        }

        func channelInactive(context: ChannelHandlerContext) {
            // Cut short: so is the client's, which sees no whole answer.
            if !done { client.close(promise: nil) }
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            context.close(promise: nil)
        }
    }
}

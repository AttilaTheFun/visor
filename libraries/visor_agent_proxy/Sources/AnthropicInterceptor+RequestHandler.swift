import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL

// One intercepted connection's requests to api.anthropic.com, one at a time
// (the HTTP server pipeline holds the next until a response has ended): each
// head given a credential (the pool's choice: AnthropicInterceptor.outgoing)
// and sent on, its body streamed after it; or, with no credential kept,
// answered 401 there and then. While Anthropic's connection is made the
// client's stream isn't read (autoRead off), and what came already is kept,
// in order, and sent once it's made. The answer comes back as it streams (a
// message's events), the credential masked should it appear.
//
// A 429 is held until it has ended, and read (ClaudeLimit): a refusal for
// the account's limit marks the account at its limit and, when another is
// there (failover on), the request, whose body was kept as it went
// (up to `replayable` bytes), is sent once more with it, on a connection of
// its own, the refusal dropped. A refusal means Anthropic didn't take the
// request, so sending it again is safe; no other answer is ever sent again.
// A 401 marks the account failing; an answer of 2xx clears that.
//
// A connection quiet for `idleTimeout` with no request in hand (between two,
// or before the first) is closed: the client opens another when it needs
// one. Never while an answer is awaited or streaming, however long.

extension AnthropicInterceptor {
    /// The most of a request's body kept to send again.
    static let replayable = 32 * 1024 * 1024
    /// The most of a 429 read before it goes on as it came.
    static let heldAnswer = 256 * 1024

    final class RequestHandler: ChannelInboundHandler {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart

        /// Where the request in hand is: its head sent once Anthropic's
        /// connection is made (`connecting`: what comes meanwhile is kept),
        /// then streamed on; or answered here.
        enum Phase {
            case idle, connecting, forwarding, answered
        }

        let interceptor: AnthropicInterceptor
        let caller: EgressProxy.Caller
        private var phase = Phase.idle {
            didSet { if phase == .idle { rest() } else { resting?.cancel(); resting = nil } }
        }
        /// The connection's close, unless a request comes first.
        private var resting: Scheduled<Void>?
        private var waiting: [HTTPServerRequestPart] = []
        private var ended = false
        private var upstream: Channel?
        /// A connection let go for a request sent again: its close isn't the client's.
        private(set) var retired: Channel?
        private var context: ChannelHandlerContext?
        /// The request in hand as the client sent it, its credential, and its
        /// body as kept (none once past `replayable`).
        private var given: HTTPRequestHead?
        private(set) var credential: ClaudeCredentialPool.Credential?
        private var body: [ByteBuffer] = []
        private var bodyBytes = 0
        private var keepsBody = true
        private var sentAgain = false

        init(interceptor: AnthropicInterceptor, caller: EgressProxy.Caller) {
            self.interceptor = interceptor
            self.caller = caller
        }

        func handlerAdded(context: ChannelHandlerContext) {
            self.context = context
            rest()
        }

        func handlerRemoved(context: ChannelHandlerContext) {
            resting?.cancel()
            resting = nil
            self.context = nil
        }

        /// No request in hand: closed after `idleTimeout`.
        private func rest() {
            resting?.cancel()
            guard let channel = context?.channel else { return }
            resting = channel.eventLoop.scheduleTask(in: interceptor.idleTimeout) { channel.close(promise: nil) }
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let part = unwrapInboundIn(data)
            switch part {
            case .head(let head):
                waiting = []
                ended = false
                body = []
                bodyBytes = 0
                keepsBody = true
                sentAgain = false
                given = head
                // Its own credential (the container's sign-in): as it came.
                if AnthropicInterceptor.ownCredential(head.headers) { return forward(context, head, credential: nil) }
                guard let credential = interceptor.pool.choose() else { return refuse(context, head) }
                forward(context, head, credential: credential)
            case .body(let buffer):
                if phase == .connecting || phase == .forwarding { keep(buffer) }
                switch phase {
                case .connecting: waiting.append(part)
                case .forwarding: upstream?.writeAndFlush(HTTPClientRequestPart.body(.byteBuffer(buffer)), promise: nil)
                case .idle, .answered: break
                }
            case .end:
                ended = true
                switch phase {
                case .connecting: waiting.append(part)
                case .forwarding: upstream?.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
                case .answered:
                    // The refusal went before the body ended: now the next may come.
                    phase = .idle
                case .idle: break
                }
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            phase = .answered
            waiting = []
            body = []
            upstream?.close(promise: nil)
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            upstream?.close(promise: nil)
            context.close(promise: nil)
        }

        /// The body kept as it goes, to send again; past `replayable`, none.
        private func keep(_ buffer: ByteBuffer) {
            guard keepsBody else { return }
            if bodyBytes + buffer.readableBytes > AnthropicInterceptor.replayable {
                keepsBody = false
                body = []
                return
            }
            body.append(buffer)
            bodyBytes += buffer.readableBytes
        }

        /// No credential: 401, and the rest of the request read and left.
        private func refuse(_ context: ChannelHandlerContext, _ head: HTTPRequestHead) {
            phase = .answered
            interceptor.log("\(caller.session) \(head.method.rawValue) \(AnthropicInterceptor.host)\(Self.template(head.uri)) refused: no Claude credential")
            interceptor.record(caller, method: head.method.rawValue, uri: head.uri, .refused)
            write(context, AnthropicInterceptor.refusal())
        }

        /// An answer of the proxy's own, whole.
        private func write(_ context: ChannelHandlerContext, _ answer: (HTTPResponseHead, [UInt8])) {
            var buffer = context.channel.allocator.buffer(capacity: answer.1.count)
            buffer.writeBytes(answer.1)
            context.write(wrapOutboundOut(.head(answer.0)), promise: nil)
            context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        }

        /// The request sent on: its head with the credential, then its body as
        /// it comes.
        private func forward(_ context: ChannelHandlerContext, _ given: HTTPRequestHead, credential: ClaudeCredentialPool.Credential?) {
            interceptor.log("\(caller.session) \(given.method.rawValue) \(AnthropicInterceptor.host)\(Self.template(given.uri)) forwarded"
                + (credential == nil ? " with its own credential" : ""))
            send(context, given, credential: credential)
        }

        /// `given` sent with `credential` (nil: its own) once Anthropic's
        /// connection is made, and what's waiting after it.
        private func send(_ context: ChannelHandlerContext, _ given: HTTPRequestHead, credential: ClaudeCredentialPool.Credential?) {
            self.credential = credential
            var head = given
            head.headers = credential.map { AnthropicInterceptor.outgoing(given.headers, token: $0.token) } ?? AnthropicInterceptor.passedOn(given.headers)
            phase = .connecting
            _ = context.channel.setOption(ChannelOptions.autoRead, value: false)
            let handler = NIOLoopBound(self, eventLoop: context.eventLoop)
            let bound = NIOLoopBound(context, eventLoop: context.eventLoop)
            let sent = head
            connect(context).whenComplete { result in
                let context = bound.value
                let handled = handler.value
                // The client gone meanwhile: Anthropic's connection let go.
                guard handled.phase == .connecting else {
                    if case .success(let channel) = result { channel.close(promise: nil) }
                    return
                }
                switch result {
                case .failure(let error):
                    handled.waiting = []
                    handled.phase = .answered
                    handled.interceptor.log("\(handled.caller.session) \(AnthropicInterceptor.host) can't be reached: \(error)")
                    handled.interceptor.record(handled.caller, method: sent.method.rawValue, uri: sent.uri, .unreachable)
                    handled.write(context, Self.unreachable())
                    if handled.ended { handled.phase = .idle } else { context.close(promise: nil) }
                case .success(let channel):
                    handled.interceptor.record(handled.caller, method: sent.method.rawValue, uri: sent.uri, .forwarded)
                    channel.write(HTTPClientRequestPart.head(sent), promise: nil)
                    for part in handled.waiting {
                        switch part {
                        case .body(let buffer): channel.write(HTTPClientRequestPart.body(.byteBuffer(buffer)), promise: nil)
                        case .end: channel.write(HTTPClientRequestPart.end(nil), promise: nil)
                        case .head: break
                        }
                    }
                    handled.waiting = []
                    handled.phase = .forwarding
                    channel.flush()
                    // The rest of the body as it comes, now there's somewhere to send it.
                    _ = context.channel.setOption(ChannelOptions.autoRead, value: true)
                }
            }
        }

        /// A 429, read whole: whether it was dropped, the request sent
        /// again with the next account (a limit's refusal, the request all
        /// sent and kept, not sent again before, another account there). A
        /// limit's refusal marks the account either way.
        func refused(_ head: HTTPResponseHead, body: [UInt8]) -> Bool {
            guard let credential, let until = ClaudeLimit.until(status: head.status, headers: head.headers, body: body, now: interceptor.pool.currentTime) else {
                return false
            }
            interceptor.pool.limited(credential, until: until)
            guard !sentAgain, ended, keepsBody, let given, let context, let next = interceptor.pool.next(after: credential) else { return false }
            sentAgain = true
            interceptor.log("\(caller.session) \(given.method.rawValue) \(AnthropicInterceptor.host)\(Self.template(given.uri)) "
                + "refused at \(credential.name)'s limit: sent again with \(next.name)")
            retired = upstream
            upstream = nil
            retired?.close(promise: nil)
            waiting = self.body.map { .body($0) } + [.end(nil)]
            send(context, given, credential: next)
            return true
        }

        /// Anthropic answered `status` with `credential`: a 401 marks it
        /// failing, a 2xx clears that.
        func answered(_ status: HTTPResponseStatus, with credential: ClaudeCredentialPool.Credential) {
            if status == .unauthorized {
                interceptor.pool.failing(credential)
            } else if (200..<300).contains(status.code) {
                interceptor.pool.answered(credential)
            }
        }

        /// Anthropic not reached: 502, in its error form.
        static func unreachable() -> (HTTPResponseHead, [UInt8]) {
            let object: [String: Any] = ["type": "error", "error": ["type": "api_error", "message": "Visor's agent-proxy couldn't reach api.anthropic.com."]]
            let bytes = Array((try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data())
            var headers = HTTPHeaders()
            headers.add(name: "content-type", value: "application/json")
            headers.add(name: "content-length", value: "\(bytes.count)")
            return (HTTPResponseHead(version: .http1_1, status: .badGateway, headers: headers), bytes)
        }

        /// The connection to Anthropic, made once for this client's requests
        /// (and again for one sent again).
        private func connect(_ context: ChannelHandlerContext) -> EventLoopFuture<Channel> {
            if let upstream, upstream.isActive { return context.eventLoop.makeSucceededFuture(upstream) }
            let address = interceptor.upstream.address(AnthropicInterceptor.host)
            let tls = interceptor.upstreamContext
            let client = context.channel
            let handler = NIOLoopBound(self, eventLoop: context.eventLoop)
            return ClientBootstrap(group: context.eventLoop)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        let operations = channel.pipeline.syncOperations
                        try operations.addHandler(try NIOSSLClientHandler(context: tls, serverHostname: AnthropicInterceptor.host))
                        try operations.addHTTPClientHandlers()
                        try operations.addHandler(UpstreamHandler(client: client, request: handler))
                    }
                }
                .connect(host: address.host, port: address.port)
                .map { channel in
                    handler.value.upstream = channel
                    return channel
                }
        }

        /// The response has ended: the next request may come.
        func responded() { phase = .idle }

        /// A path as the log keeps it: without its query.
        static func template(_ uri: String) -> String {
            uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? uri
        }
    }

    /// Anthropic's answer, back to the client as it streams, the credential
    /// masked in it: in its headers, and in its body however the body is
    /// split. A 429 is held whole first, for the request handler to read.
    final class UpstreamHandler: ChannelInboundHandler {
        typealias InboundIn = HTTPClientResponsePart

        let client: Channel
        let request: NIOLoopBound<RequestHandler>
        private var scrubber = GitHubInterceptor.Scrubber(token: "")
        private var token = ""
        /// A 429 held, and its body so far.
        private var held: HTTPResponseHead?
        private var heldBody: [UInt8] = []

        init(client: Channel, request: NIOLoopBound<RequestHandler>) {
            self.client = client
            self.request = request
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case .head(let head):
                let credential = request.value.credential
                token = credential?.token ?? ""
                scrubber = GitHubInterceptor.Scrubber(token: token)
                if let credential { request.value.answered(head.status, with: credential) }
                if head.status == .tooManyRequests {
                    held = head
                    heldBody = []
                } else {
                    pass(head)
                }
            case .body(let buffer):
                if held != nil {
                    heldBody += Array(buffer.readableBytesView)
                    if heldBody.count > AnthropicInterceptor.heldAnswer { release() }
                    return
                }
                let passed = scrubber.pass(Array(buffer.readableBytesView))
                guard !passed.isEmpty else { return }
                client.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: passed))), promise: nil)
            case .end(let trailers):
                if let head = held {
                    held = nil
                    if request.value.refused(head, body: heldBody) {
                        heldBody = []
                        return
                    }
                    pass(head)
                    passBody(heldBody)
                    heldBody = []
                }
                let rest = scrubber.finish()
                if !rest.isEmpty { client.write(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: rest))), promise: nil) }
                client.writeAndFlush(HTTPServerResponsePart.end(trailers.map { GitHubInterceptor.scrubbed($0, token) }), promise: nil)
                request.value.responded()
            }
        }

        /// The head on to the client, masked.
        private func pass(_ given: HTTPResponseHead) {
            var head = given
            head.headers = GitHubInterceptor.scrubbed(head.headers, token)
            client.writeAndFlush(HTTPServerResponsePart.head(head), promise: nil)
        }

        private func passBody(_ bytes: [UInt8]) {
            let passed = scrubber.pass(bytes)
            guard !passed.isEmpty else { return }
            client.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: passed))), promise: nil)
        }

        /// A 429 too long to be a refusal: on as it came, the rest streamed.
        private func release() {
            guard let head = held else { return }
            held = nil
            pass(head)
            passBody(heldBody)
            heldBody = []
        }

        func channelInactive(context: ChannelHandlerContext) {
            // One let go for a request sent again: the client stays.
            if request.value.retired !== context.channel { client.close(promise: nil) }
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            context.close(promise: nil)
        }
    }
}

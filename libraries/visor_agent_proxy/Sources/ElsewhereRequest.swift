// One HTTP request to a server that is never this computer itself: its name
// resolved once and each address checked before it's connected to
// (agent_proxy_connect_tcp_egress, private ones allowed), as the MCP
// pass-through connects an endpoint marked `elsewhereOnly`. What Visor's
// check of such a server is made with. A redirect is its answer, never followed.

import CAgentProxyPOSIX
import Foundation

public struct ElsewhereRequest: Sendable {
    public var url: String
    public var method: String
    public var headers: [String: String]
    public var body: Data
    /// Seconds for all of it, its connection apart.
    public var timeout: Double
    /// A test's: its stand-in server can only be on this computer.
    var reachesOwn = false
    /// The longest answer read.
    static let longest = 16 << 20

    public init(url: String, method: String, headers: [String: String], body: Data, timeout: Double) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }

    /// The addresses `host` leads to, IPv4 and IPv6; none where any is this
    /// computer's own; nil where it can't be resolved.
    public static func addresses(of host: String) -> [String]? {
        var text = [CChar](repeating: 0, count: 8 << 10)
        let count = agent_proxy_elsewhere_addresses(host, &text, text.count)
        guard count >= 0 else { return nil }
        return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// The answer: its status, its headers (names in lowercase) and its body.
    public func answer() async throws -> (status: Int, headers: [String: String], body: Data) {
        try await withCheckedThrowingContinuation { done in
            // Its own thread: it waits, which none of Swift's pool may.
            Thread.detachNewThread { done.resume(with: Result { try waited() }) }
        }
    }

    private func waited() throws -> (status: Int, headers: [String: String], body: Data) {
        guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, let port = UInt16(exactly: parts.port ?? (scheme == "https" ? 443 : 80)) else {
            throw ElsewhereError(why: "its address is not an HTTP one")
        }
        let secure = scheme == "https"
        let path = (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        var lines = ["\(method) \(path) HTTP/1.1", "Host: " + (secure && port == 443 ? host : "\(host):\(port)")]
        lines += headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        lines += ["Content-Length: \(body.count)", "Connection: close"]
        guard !lines.contains(where: { $0.unicodeScalars.contains { $0 == "\r" || $0 == "\n" } }) else {
            throw ElsewhereError(why: "a header has a line break")
        }
        var connected = NativeMCPProxy.connectUpstream(host, port, elsewhereOnly: !reachesOwn)
        var tls: UpstreamTLS?
        defer { tls?.stop() }
        if secure, let socket = connected.socket {
            guard let made = try? UpstreamTLS() else {
                close(socket)
                throw ElsewhereError(why: "TLS can't be had here")
            }
            tls = made
            connected = made.open(socket, host: host)
        }
        guard let socket = connected.socket else { throw ElsewhereError(why: connected.why) }
        defer { close(socket) }
        NativeMCPProxy.send(socket, Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body)
        let end = ContinuousClock.now + .seconds(timeout)
        var read = Data(), buffer = [UInt8](repeating: 0, count: 64 << 10)
        while read.count <= Self.longest {
            let left = (end - .now) / .milliseconds(1)
            guard left >= 1 else { throw ElsewhereError(why: "it didn't answer in time") }
            agent_proxy_set_receive_timeout_ms(socket, Int32(min(left, 600_000)))
            let count = buffer.withUnsafeMutableBytes { Foundation.read(socket, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw ElsewhereError(why: errno == EAGAIN || errno == EWOULDBLOCK ? "it didn't answer in time" : String(cString: strerror(errno)))
            }
            if count > 0 { read.append(contentsOf: buffer[0..<count]) }
            if let answer = Self.parsed(read, ended: count == 0) { return answer }
            if count == 0 { throw ElsewhereError(why: "its answer was cut short") }
        }
        throw ElsewhereError(why: "its answer is too long")
    }

    /// The answer in `bytes`, once all of it is there: by its length, its last
    /// chunk, or the connection's end. Nil until then.
    static func parsed(_ bytes: Data, ended: Bool) -> (status: Int, headers: [String: String], body: Data)? {
        guard let blank = bytes.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: bytes[..<blank.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let status = NativeMCPProxy.status(of: Data(bytes.prefix(32)))
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = Data(bytes[blank.upperBound...])
        if headers["transfer-encoding"]?.lowercased() == "chunked" {
            guard ended || body.suffix(5) == Data("0\r\n\r\n".utf8) else { return nil }
            return NativeMCPProxy.dechunked(body).map { (status, headers, $0) }
        }
        if let length = headers["content-length"].flatMap({ Int($0) }), length >= 0 {
            return body.count >= length ? (status, headers, Data(body.prefix(length))) : nil
        }
        return ended || status == 204 || status == 304 ? (status, headers, body) : nil
    }
}

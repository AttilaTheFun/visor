// The relay end of a container that is let out nowhere: it answers the check
// a container's start makes (RelayHealthCheck) and refuses everything else.
// It opens no connection of its own, and lets in one container alone, by the
// name and the token its relay gives (HostRelay).

import CAgentProxyPOSIX
import Foundation
import VisorAgentProxy

public final class ClosedRelay: Sendable {
    /// The container of //tools/e2e/container's `--devices`.
    public static let devicesCheck = "visor-devices-test"

    public let port: Int
    public let container: String
    public let token: String
    private let listener: Int32
    private let log: @Sendable (String) -> Void

    /// Listening on loopback at `port`; nil when it can't be had.
    public init?(port: Int, container: String, token: String = UUID().uuidString, log: @escaping @Sendable (String) -> Void = { _ in }) {
        guard let number = UInt16(exactly: port) else { return nil }
        listener = agent_proxy_listen(number, 0)
        guard listener >= 0 else { return nil }
        self.port = port
        self.container = container
        self.token = token
        self.log = log
    }

    /// On the first of `ports` that can be had. A loop, not a lazy sequence's
    /// `first`: that makes its element twice, and the second time the port is
    /// taken, by the first.
    public static func listening(on ports: Range<Int>, container: String, log: @escaping @Sendable (String) -> Void = { _ in }) -> ClosedRelay? {
        for port in ports {
            if let relay = ClosedRelay(port: port, container: container, log: log) { return relay }
        }
        return nil
    }

    public func start() {
        Thread.detachNewThread { [self] in
            while true {
                let stream = agent_proxy_accept(listener)
                if stream < 0 { return }
                Thread.detachNewThread { [self] in serve(stream) }
            }
        }
    }

    /// Once only.
    public func stop() {
        agent_proxy_shutdown(listener)
        close(listener)
    }

    private func serve(_ stream: Int32) {
        defer { close(stream) }
        guard let header = try? ProxyProtocolHeader.read(from: stream, within: 2) else { return log("a stream without a header: closed") }
        guard header.admittedLease(tokenFor: { $0 == container ? token : nil }) != nil else {
            return log("a stream of \(header.leaseID ?? "no container"), or without its token: closed")
        }
        agent_proxy_set_receive_timeout(stream, 10)
        var heard: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while heard.count < 64 << 10, !String(decoding: heard, as: UTF8.self).contains("\r\n\r\n") {
            let count = buffer.withUnsafeMutableBytes { read(stream, $0.baseAddress, $0.count) }
            guard count > 0 else { return }
            heard += buffer[0..<count]
        }
        let healthy = String(decoding: heard, as: UTF8.self).hasPrefix("GET / HTTP/1.1\r\n")
        let body = healthy ? RelayHealthCheck.answer : "This container is let out nowhere."
        let answer = Array(("HTTP/1.1 \(healthy ? "200 OK" : "403 Forbidden")\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n\r\n" + body).utf8)
        _ = answer.withUnsafeBytes { write(stream, $0.baseAddress, $0.count) }
    }
}

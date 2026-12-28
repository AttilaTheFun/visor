// A request that carries a secret to an address a person named
// (OutgoingRequest.followsRedirects off): a redirect is its answer, and the
// address it names hears nothing. Another request's is followed.

import Foundation
import Glibc
import Synchronization
import VisorServer
import VisorServerLinux
import Testing

/// A loopback server that answers every request the same, and keeps them.
private final class StandIn: Sendable {
    let heard = Mutex<[String]>([])
    let port: UInt16
    private let listener: Int32

    init(answering answer: String) {
        let listener = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(listener, $0, size)
                _ = getsockname(listener, $0, &size)
            }
        }
        _ = listen(listener, 8)
        port = UInt16(bigEndian: address.sin_port)
        self.listener = listener
        Thread.detachNewThread { [self] in
            while case let connection = accept(listener, nil, nil), connection >= 0 {
                var buffer = [UInt8](repeating: 0, count: 8192)
                let count = read(connection, &buffer, buffer.count)
                heard.withLock { $0.append(String(decoding: buffer.prefix(max(0, count)), as: UTF8.self)) }
                _ = Array(answer.utf8).withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
                close(connection)
            }
        }
    }

    func stop() {
        shutdown(listener, Int32(SHUT_RDWR))
        close(listener)
    }
}

@Suite struct RedirectTests {
    @Test func aSecretsRequestIsntSentOn() async throws {
        let other = StandIn(answering: "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
        defer { other.stop() }
        let sending = StandIn(answering: "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:\(other.port)/mcp\r\nContent-Length: 0\r\n"
            + "Connection: close\r\n\r\n")
        defer { sending.stop() }
        var request = OutgoingRequest(url: "http://127.0.0.1:\(sending.port)/mcp", method: "POST", headers: ["API_KEY": "key-1"], body: Data("{}".utf8))
        request.followsRedirects = false
        let answer = try await FoundationNetworkingFetching().fetch(request)
        #expect(answer.status == 307)
        #expect(sending.heard.withLock { $0.first }?.contains("key-1") == true && other.heard.withLock { $0.isEmpty })

        request.followsRedirects = true
        request.headers = [:]
        #expect(try await FoundationNetworkingFetching().fetch(request).status == 200)
    }
}

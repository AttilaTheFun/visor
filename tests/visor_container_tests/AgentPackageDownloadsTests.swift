// AgentPackageDownloads against a listener on loopback: the whole of an
// answer, none past its limit, and no redirect followed.

import CAgentProxyPOSIX
import Foundation
import Testing
@testable import VisorContainerCore

@Suite struct AgentPackageDownloadsTests {
    /// Answers each connection with `answer`, closing it, until let go of.
    private func serve(_ answer: String) throws -> (url: URL, stop: @Sendable () -> Void) {
        let (socket, port) = try #require(LoopbackPorts.listener())
        Thread.detachNewThread {
            while true {
                let peer = accept(socket, nil, nil)
                guard peer >= 0 else { return }
                var asked = [UInt8](repeating: 0, count: 4096)
                _ = Foundation.read(peer, &asked, asked.count)
                let bytes = Array(answer.utf8)
                _ = Foundation.write(peer, bytes, bytes.count)
                close(peer)
            }
        }
        return (URL(string: "http://127.0.0.1:\(port)/a")!, {
            _ = shutdown(socket, 2)
            close(socket)
        })
    }

    private func answer(_ body: String, _ status: String = "200 OK", more: String = "", length: Bool = true) -> String {
        "HTTP/1.1 \(status)\r\n\(more)" + (length ? "Content-Length: \(body.utf8.count)\r\n" : "") + "Connection: close\r\n\r\n" + body
    }

    @Test func anAnswerIsReadOrPutInAFile() async throws {
        let served = try serve(answer("words"))
        defer { served.stop() }
        #expect(try await AgentPackageDownloads().read(served.url, limit: 5) == Data("words".utf8))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try await AgentPackageDownloads().download(served.url, to: file, limit: 5)
        #expect(try Data(contentsOf: file) == Data("words".utf8))
    }

    /// Whether or not it says its length beforehand.
    @Test(arguments: [true, false]) func oneTooLongIsStopped(length: Bool) async throws {
        let served = try serve(answer("words", length: length))
        defer { served.stop() }
        await #expect(throws: AgentPackageError.tooBig) { _ = try await AgentPackageDownloads().read(served.url, limit: 4) }
    }

    @Test func aRedirectOrARefusalIsNoAnswer() async throws {
        let other = try serve(answer("elsewhere"))
        defer { other.stop() }
        let moved = try serve(answer("", "302 Found", more: "Location: \(other.url)\r\n"))
        defer { moved.stop() }
        await #expect(throws: AgentPackageError.answered(302)) { _ = try await AgentPackageDownloads().read(moved.url, limit: 100) }
        let missing = try serve(answer("no", "404 Not Found"))
        defer { missing.stop() }
        await #expect(throws: AgentPackageError.answered(404)) { _ = try await AgentPackageDownloads().read(missing.url, limit: 100) }
    }
}

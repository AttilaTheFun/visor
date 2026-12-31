import CAgentProxyPOSIX
import Foundation
@testable import VisorAgentProxy
import XCTest

final class ElsewhereRequestTests: XCTestCase {
    private static let interfaces: [String] = {
        var text = [CChar](repeating: 0, count: 8 << 10)
        _ = agent_proxy_interface_addresses(&text, text.count)
        return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self).split(separator: "\n").map(String.init)
    }()

    /// By every address a name has, IPv6 and IPv4 inside IPv6 too: all of
    /// loopback, and this computer's own networks'.
    func testANamesAddressesAreNoneWhereAnyIsThisComputers() {
        for own in ["127.0.0.1", "127.0.0.2", "localhost", "0.0.0.0", "::1", "::ffff:127.0.0.1", "64:ff9b::7f00:1"] {
            XCTAssertEqual(ElsewhereRequest.addresses(of: own) ?? [], [], own)
        }
        XCTAssertEqual(ElsewhereRequest.addresses(of: "127.0.0.2"), [])
        for own in Self.interfaces { XCTAssertEqual(ElsewhereRequest.addresses(of: own), [], own) }
        // Private ones are a network's: another computer there may be meant.
        for other in ["203.0.113.7", "10.1.2.3", "2001:db8::7"] where !Self.interfaces.contains(other) {
            XCTAssertEqual(ElsewhereRequest.addresses(of: other), [other])
        }
        // A label too long to be asked for: some resolvers answer any other name.
        XCTAssertNil(ElsewhereRequest.addresses(of: String(repeating: "a", count: 64) + ".invalid"))
    }

    func testThisComputerIsNeverAsked() async throws {
        let endpoint = try XCTUnwrap(FakeEndpoint())
        defer { endpoint.stop() }
        var request = ElsewhereRequest(url: "http://127.0.0.1:\(endpoint.port)/mcp?a=b", method: "POST", headers: ["X-One": "1"], body: Data("{}".utf8), timeout: 10)
        do {
            _ = try await request.answer()
            XCTFail("it was asked")
        } catch let error as ElsewhereError {
            XCTAssertTrue(error.why.contains("this computer itself"), error.why)
        }
        XCTAssertTrue(endpoint.requests.withLock { $0.isEmpty })
        // Another's, as a server on this computer can stand in for it.
        request.reachesOwn = true
        let answer = try await request.answer()
        XCTAssertEqual(answer.status, 200)
        XCTAssertFalse(answer.body.isEmpty)
        let seen = try XCTUnwrap(endpoint.requests.withLock { $0.first })
        XCTAssertTrue(seen.hasPrefix("POST /mcp?a=b HTTP/1.1\r\n") && seen.contains("X-One: 1\r\n"), seen)
        request.headers = ["X-One": "1\r\nX-Two: 2"]
        await XCTAssertThrowsErrorAsync(request)
    }

    func testAnAnswerIsWholeByItsLengthItsLastChunkOrItsEnd() {
        func parsed(_ text: String, ended: Bool = false) -> (status: Int, headers: [String: String], body: Data)? {
            ElsewhereRequest.parsed(Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8), ended: ended)
        }
        XCTAssertNil(parsed("HTTP/1.1 200 OK\nContent-Length: 4\n\nab"))
        XCTAssertNil(parsed("HTTP/1.1 200 OK\nContent-Length: 4\n\nab", ended: true), "cut short")
        XCTAssertEqual(parsed("HTTP/1.1 200 OK\nContent-Length: 4\nMcp-Session-Id: s\n\nabcd")?.headers["mcp-session-id"], "s")
        XCTAssertNil(parsed("HTTP/1.1 200 OK\nTransfer-Encoding: chunked\n\n2\nab\n"))
        XCTAssertEqual(parsed("HTTP/1.1 200 OK\nTransfer-Encoding: chunked\n\n2\nab\n0\n\n")?.body, Data("ab".utf8))
        XCTAssertNil(parsed("HTTP/1.1 200 OK\n\nab"))
        XCTAssertEqual(parsed("HTTP/1.1 302 Found\nLocation: http://127.0.0.1/\n\nab", ended: true)?.status, 302, "an answer, not followed")
    }

    private func XCTAssertThrowsErrorAsync(_ request: ElsewhereRequest) async {
        do {
            _ = try await request.answer()
            XCTFail("a line break in a header was sent")
        } catch {}
    }
}

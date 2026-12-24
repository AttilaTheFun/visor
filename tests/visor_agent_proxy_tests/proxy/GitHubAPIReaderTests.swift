// The checks' reads of GitHub (GitHubAPIReader), of a server on loopback.

import CAgentProxyPOSIX
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import VisorAgentProxy
import XCTest

final class GitHubAPIReaderTests: XCTestCase {
    /// GitHub lets an answer be used again for a minute (`max-age=60`): a
    /// check asks again all the same, so a run read as pending is read as
    /// completed once it is.
    func testEveryReadIsAskedAfresh() async throws {
        let asked = Locked<Int>(0)
        let server = try XCTUnwrap(LoopbackServer { connection in
            var heard = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while heard.range(of: Data("\r\n\r\n".utf8)) == nil {
                let count = buffer.withUnsafeMutableBytes { read(connection, $0.baseAddress, $0.count) }
                if count <= 0 { break }
                heard.append(contentsOf: buffer[0..<count])
            }
            let time = asked.withLock { count -> Int in
                count += 1
                return count
            }
            let body = #"{"status":"\#(time == 1 ? "pending" : "completed")"}"#
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "GMT")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            let answer = Array("""
                HTTP/1.1 200 OK\r
                Date: \(formatter.string(from: Date()))\r
                Content-Type: application/json\r
                Cache-Control: private, max-age=60, s-maxage=60\r
                Content-Length: \(body.utf8.count)\r
                Connection: close\r
                \r
                \(body)
                """.utf8)
            _ = answer.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
            close(connection)
        })
        defer { server.stop() }
        let reader = GitHubAPIReader(token: "test", base: try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)")))

        let before = await reader.get("/repos/o/r/actions/runs/1")
        let after = await reader.get("/repos/o/r/actions/runs/1")

        XCTAssertEqual(before["status"]?.string, "pending")
        XCTAssertEqual(after["status"]?.string, "completed")
        XCTAssertEqual(asked.withLock { $0 }, 2)
        XCTAssertNil(URLSession.visorEphemeral.configuration.urlCache)
    }
}

// An interceptor that couldn't be made at agent-proxy's start (its
// authority unreadable: a locked keychain) is made again until it can be,
// and put in place with no restart; meanwhile the hosts it guards are taken
// and refused (the stream closed, said), never plain egress, and a host it
// doesn't guard is left to the tunnel.

import Foundation
import Synchronization
@testable import VisorAgentProxy
import XCTest
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// An interceptor that takes every CONNECT and keeps what it's given.
private final class Taker: GitHubIntercepting {
    let adopted = Mutex<[String]>([])

    func intercepts(_ destination: EgressProxy.Destination) -> Bool { true }

    func adopt(_ client: Int32, host: String, caller: EgressProxy.Caller) {
        adopted.withLock { $0.append(host) }
        close(client)
    }
}

final class LateInterceptorTests: XCTestCase {
    private let caller = EgressProxy.Caller(lease: "lease-1")

    /// A connected pair: the end handed over, and the end that reads it.
    private func pair() -> (handed: Int32, other: Int32) {
        var ends: [Int32] = [0, 0]
        #if canImport(Glibc)
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &ends), 0)
        #else
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
        #endif
        return (ends[0], ends[1])
    }

    /// Whether the other end sees its stream closed: a read of nothing.
    private func closed(_ other: Int32) -> Bool {
        var byte: UInt8 = 0
        defer { close(other) }
        return read(other, &byte, 1) == 0
    }

    func testWhileItIsntThereItsHostsAreRefusedAndOthersAreLeftAlone() {
        let lines = Lines()
        let late = LateInterceptor<Taker>(name: "github", guarded: Set(GitHubHosts.all), log: { lines.add($0) })
        XCTAssertTrue(late.intercepts(EgressProxy.Destination(host: "api.github.com", port: 443)), "taken, never plain egress")
        XCTAssertTrue(late.intercepts(EgressProxy.Destination(host: "GitHub.com", port: 443)))
        XCTAssertFalse(late.intercepts(EgressProxy.Destination(host: "example.com", port: 443)), "not its host: the tunnel's")
        XCTAssertFalse(late.intercepts(EgressProxy.Destination(host: "github.com", port: 22)), "not port 443")
        let (handed, other) = pair()
        late.adopt(handed, host: "github.com", caller: caller)
        XCTAssertTrue(closed(other), "refused: the stream closed")
        XCTAssertTrue(lines.all.contains { $0.contains("lease-1 github.com refused") && $0.contains("never plain egress") }, "\(lines.all)")
    }

    func testAnUnguardedOneIsPlainEgressUntilItIsThere() {
        let late = LateInterceptor<Taker>(name: "anthropic", log: { _ in })
        XCTAssertFalse(late.intercepts(EgressProxy.Destination(host: "api.anthropic.com", port: 443)))
    }

    func testItIsMadeAgainUntilItCanBeThenTakesItsHostsWithNoRestart() async throws {
        let lines = Lines()
        let late = LateInterceptor<Taker>(name: "github", guarded: Set(GitHubHosts.all), log: { lines.add($0) })
        let tries = Mutex(0)
        let made = Taker()
        // Fails twice (the keychain locked), then can be made.
        late.retry(every: .milliseconds(20)) {
            tries.withLock { $0 += 1; return $0 } >= 3 ? made : nil
        }
        var inPlace = false
        for _ in 0..<200 where !inPlace {
            try await Task.sleep(for: .milliseconds(10))
            inPlace = late.current != nil
        }
        XCTAssertTrue(inPlace, "put in place once it could be made")
        XCTAssertEqual(tries.withLock { $0 }, 3, "not made again once it's there")
        // Said just after it's in place, on the retry's own task.
        var said = false
        for _ in 0..<200 where !said {
            said = lines.all.contains { $0.contains("in place, with no restart") }
            if !said { try await Task.sleep(for: .milliseconds(10)) }
        }
        XCTAssertTrue(said, "\(lines.all)")
        let (handed, other) = pair()
        late.adopt(handed, host: "api.github.com", caller: caller)
        XCTAssertEqual(made.adopted.withLock { $0 }, ["api.github.com"], "the stream is the interceptor's now")
        close(other)
        late.stop { _ in }
    }
}

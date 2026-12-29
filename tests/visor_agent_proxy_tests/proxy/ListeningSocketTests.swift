// Listening sockets: what a stopped one leaves to the next.

import CAgentProxyPOSIX
import Foundation
import XCTest

@testable import VisorAgentProxy

final class ListeningSocketTests: XCTestCase {
    /// Stopped while its thread is between two accepts, a listener never takes
    /// the connections of the one opened next.
    func testAStoppedListenerTakesNothingOfTheNextOnes() throws {
        let (first, port) = try XCTUnwrap(loopbackListener(port: 0))
        let stopped = ListeningSocket(first)
        let taken = Locked(0)
        let opened = Locked<(Int32, UInt16)?>(nil)
        let ready = DispatchSemaphore(value: 0)
        stopped.start { connection in
            close(connection)
            if taken.withLock({ $0 += 1; return $0 }) > 1 { return }
            // On its own thread, which goes on to accept once this returns.
            stopped.stop()
            opened.withLock { $0 = loopbackListener(port: 0) }
            ready.signal()
        }
        let one = agent_proxy_connect_tcp("127.0.0.1", port)
        XCTAssertGreaterThanOrEqual(one, 0)
        defer { close(one) }
        XCTAssertEqual(ready.wait(timeout: .now() + 10), .success)

        let (second, next) = try XCTUnwrap(opened.withLock { $0 })
        // The stopped one's thread has had the time to accept again.
        Thread.sleep(forTimeInterval: 0.2)
        let other = agent_proxy_connect_tcp("127.0.0.1", next)
        XCTAssertGreaterThanOrEqual(other, 0)
        defer { close(other) }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(taken.withLock { $0 }, 1, "the second listener's connection went to the first")

        let theirs = Locked(0)
        let going = ListeningSocket(second)
        let came = DispatchSemaphore(value: 0)
        going.start { connection in
            close(connection)
            theirs.withLock { $0 += 1 }
            came.signal()
        }
        XCTAssertEqual(came.wait(timeout: .now() + 10), .success, "its own to take")
        going.stop()
    }

    /// Its port can be listened on again as soon as it's stopped, with an
    /// accept waiting or before it ever started; stopping twice is nothing;
    /// and its number is let go, however the two threads meet.
    func testItsPortIsFreeAtOnceAndItsNumberSoon() throws {
        var port: UInt16 = 0
        for turn in 0..<1000 {
            let (descriptor, had) = try XCTUnwrap(loopbackListener(port: port), "turn \(turn)")
            port = had
            let listener = ListeningSocket(descriptor)
            if turn % 2 == 0 {
                listener.start { close($0) }
                let client = agent_proxy_connect_tcp("127.0.0.1", port)
                XCTAssertGreaterThanOrEqual(client, 0)
                close(client)
            }
            listener.stop()
            listener.stop()
            let until = Date().addingTimeInterval(2)
            while Self.isNothing(descriptor), Date() < until { usleep(100) }
            guard !Self.isNothing(descriptor) else { return XCTFail("turn \(turn): the number is still held") }
        }
    }

    /// Whether `descriptor` is open on /dev/null, as a stopped listener's
    /// is until its thread closes it.
    private static func isNothing(_ descriptor: Int32) -> Bool {
        var status = stat()
        return fstat(descriptor, &status) == 0 && status.st_mode & S_IFMT == S_IFCHR
    }
}

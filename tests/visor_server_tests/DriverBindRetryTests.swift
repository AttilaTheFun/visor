// The driver's port not free yet when it starts (a relaunched server's old
// process still letting it go): asked for again each second, and served
// once it is free, rather than never.

import Foundation
@testable import VisorDriver
@testable import VisorServer
import Testing
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

@MainActor
@Suite struct DriverBindRetryTests {
    /// A socket listening on 127.0.0.1, as another process holding its port:
    /// one the system gives as it binds, so no other test takes it between.
    private static func hold() throws -> (socket: Int32, port: UInt16) {
        let socket = TCP.socket()
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let held = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, length) == 0 && listen(socket, 4) == 0 && getsockname(socket, $0, &length) == 0
            }
        }
        try #require(held, "a port could be held")
        return (socket, UInt16(bigEndian: address.sin_port))
    }

    /// Whether something accepts a connection on 127.0.0.1:`port` now.
    private static func answers(_ port: UInt16) -> Bool {
        let socket = TCP.socket()
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }

    @Test func aPortNotFreeYetIsServedOnceItIs() async throws {
        TestPlatform.install()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-bind-retry-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        let (held, port) = try Self.hold()
        let listening = VisorDriver.Listening(host: "127.0.0.1", port: Int(port), url: "http://127.0.0.1:\(port)", harness: "echo")
        listening.listen()
        defer { listening.stop() }
        // Its first tries meet the port taken.
        try await Task.sleep(for: .seconds(2))
        close(held)
        // Then it's the driver that answers, within its next tries.
        var served = false
        for _ in 0..<100 where !served {
            try await Task.sleep(for: .milliseconds(100))
            served = Self.answers(port)
        }
        #expect(served, "the driver listened once the port was free")
    }
}

/// Stopped while connections arrive: the driver's servers end gracefully
/// (their listening sockets closed first), never by a cancelled task, which
/// traps on a connection accepted but not yet taken (swift-nio#3784,
/// "Deinited NIOAsyncWriter without calling finish()": a crash of the
/// server's tests on main, 19 Dec 2026). Each round dials it again and
/// again as it stops; one that traps ends the test's process.
@MainActor
@Suite struct DriverStopTests {
    private nonisolated static func dial(_ port: UInt16) -> Int32 {
        let socket = TCP.socket()
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return socket
    }

    @Test func stoppedWhileConnectionsArriveItEndsGracefully() async throws {
        TestPlatform.install()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-driver-stop-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        for _ in 0..<8 {
            let port = ServerTestCase.freePort()
            let listening = VisorDriver.Listening(host: "127.0.0.1", port: Int(port), url: "http://127.0.0.1:\(port)", harness: "echo")
            listening.listen()
            var served = false
            for _ in 0..<100 where !served {
                try await Task.sleep(for: .milliseconds(20))
                let probe = Self.dial(port)
                var address = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                served = withUnsafeMutablePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(probe, $0, &length) }
                } == 0
                close(probe)
            }
            #expect(served)
            // Connections arriving as it stops, some still arriving after.
            let dialing = Task.detached {
                var open: [Int32] = []
                for _ in 0..<64 { open.append(Self.dial(port)) }
                return open
            }
            listening.stop()
            let open = await dialing.value
            #expect(await listening.stopped(within: .seconds(10)), "it ended")
            for socket in open { close(socket) }
        }
    }
}

/// A TCP socket, on either system.
private enum TCP {
    static func socket() -> Int32 {
        #if canImport(Glibc)
        Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #endif
    }
}

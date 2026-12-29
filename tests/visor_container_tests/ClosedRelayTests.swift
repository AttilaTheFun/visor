// A container's start asks its relay whether it's let out, and is refused
// without an answer. The devices check (//tools/e2e/container, --devices)
// starts one that is let out nowhere: its relay's end answers that question
// alone, for the name and token the check gives its engine.

import CAgentProxyPOSIX
import ClosedRelay
import Foundation
import Testing
import VisorAgentProxy
import VisorContainerCore

@Suite struct ClosedRelayTests {
    /// The check of `container`'s start, through its own relay (as its
    /// engine makes it: ContainerEngine+Boot), to `end`; and what a tunnel
    /// out is answered.
    private func asked(_ container: String, token: String, _ end: ClosedRelay, port: Int) throws -> (ok: Bool, line: String, tunnel: String) {
        let folder = URL(fileURLWithPath: "/tmp/vcr-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let socket = folder.appendingPathComponent("relay.sock").path
        let relay = HostRelay(socketPath: socket, port: port, lease: container, token: { token })
        try relay.start()
        defer { relay.stop() }
        let (ok, line) = RelayHealthCheck.run(path: socket, timeout: 5)
        let stream = agent_proxy_connect_unix(socket)
        defer { close(stream) }
        agent_proxy_set_receive_timeout(stream, 5)
        let request = Array("CONNECT example.com:443 HTTP/1.1\r\nHost: example.com\r\n\r\n".utf8)
        _ = request.withUnsafeBytes { write(stream, $0.baseAddress, $0.count) }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = buffer.withUnsafeMutableBytes { read(stream, $0.baseAddress, $0.count) }
        return (ok, line, String(decoding: buffer.prefix(max(count, 0)), as: UTF8.self))
    }

    private func listening() throws -> (ClosedRelay, Int) {
        let from = Int.random(in: 20_000..<60_000)
        let end = try #require(ClosedRelay.listening(on: from..<from + 100, container: ClosedRelay.devicesCheck))
        return (end, end.port)
    }

    @Test func theDevicesChecksContainerPassesItsStartsCheckAndIsLetOutNowhere() throws {
        let (end, port) = try listening()
        end.start()
        defer { end.stop() }
        let answer = try asked(ClosedRelay.devicesCheck, token: end.token, end, port: port)
        #expect(answer.ok, "\(answer.line)")
        #expect(answer.tunnel.hasPrefix("HTTP/1.1 403"), "\(answer.tunnel)")
    }

    @Test func anotherNameOrTokenGetsNoAnswer() throws {
        let (end, port) = try listening()
        end.start()
        defer { end.stop() }
        #expect(try !asked("visor-sessions", token: end.token, end, port: port).ok)
        #expect(try !asked(ClosedRelay.devicesCheck, token: "another", end, port: port).ok)
    }

    /// A port that's taken is passed over, and each of the others is taken once.
    @Test func itTakesTheFirstPortThatsFree() throws {
        let (first, port) = try listening()
        defer { first.stop() }
        let next = try #require(ClosedRelay.listening(on: port..<port + 100, container: "another"))
        defer { next.stop() }
        #expect(next.port > port)
        #expect(ClosedRelay.listening(on: port..<port + 1, container: "another") == nil)
    }
}

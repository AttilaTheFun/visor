// agent-proxy's entries at the relay (docs/agent-proxy-host-rules.md): a
// container's request to an entry's http host, by CONNECT or as plain HTTP,
// goes on with the entry's headers put on, the guest's own of those names and
// Visor's mark taken off; the entry as it is at that request (an edit applies
// to the next one); and a host no entry is for is a tunnel as before.

import CAgentProxyPOSIX
import Foundation
import Synchronization
import Testing
@testable import VisorAgentProxy
@testable import VisorAgentProxyHost
import VisorServer

@Suite struct EntryTunnelTests {
    private static let relayToken = "relay-secret"

    /// The relay, its egress proxy with `entries` (the tests' servers on loopback).
    private func relay(_ lookup: @escaping EntryTunnel.Lookup) throws -> (RelayListener, Int, EntryTunnel) {
        let dial: @Sendable (EgressProxy.Destination) -> Int32 = { agent_proxy_connect_tcp($0.host, $0.port) }
        let entries = EntryTunnel(lookup: lookup, dial: dial, log: { _ in })
        let proxy = EgressProxy(connect: dial, entries: entries, log: { _ in })
        for _ in 0..<20 {
            let port = Int.random(in: 20000...45000)
            guard let relay = RelayListener(port: port, relayToken: { Self.relayToken }, proxy: proxy, log: { _ in }) else { continue }
            relay.start()
            return (relay, port, entries)
        }
        throw RelayUnavailable()
    }

    struct RelayUnavailable: Error {}

    /// A CONNECT through the relay, its answer read, then `request`, and the answer to that.
    private static func tunnel(_ port: Int, to target: String, _ request: String, halfClose: Bool = false) -> (connect: String, answer: String) {
        let connection = agent_proxy_connect_tcp("127.0.0.1", UInt16(port))
        guard connection >= 0 else { return ("", "") }
        defer { close(connection) }
        let head = Array(("CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\r\n").utf8)
        let bytes = ProxyProtocolHeader.relayed(lease: "visor-sessions", relayToken: relayToken).encoded() + head
        _ = bytes.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
        let established = readHead(connection)
        _ = Array(request.utf8).withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
        if halfClose { agent_proxy_shutdown_write(connection) }
        return (established, readAll(connection))
    }

    /// Bytes up to the end of a head (a blank line).
    private static func readHead(_ connection: Int32) -> String {
        var data = Data()
        var byte = [UInt8](repeating: 0, count: 1)
        while !String(decoding: data, as: UTF8.self).hasSuffix("\r\n\r\n") {
            let count = byte.withUnsafeMutableBytes { read(connection, $0.baseAddress, 1) }
            if count <= 0 { break }
            data.append(byte[0])
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func readAll(_ connection: Int32) -> String {
        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(connection, $0.baseAddress, $0.count) }
            if count <= 0 { break }
            answer.append(contentsOf: buffer[0..<count])
        }
        return String(decoding: answer, as: UTF8.self)
    }

    @Test func aRequestToAnEntrysHostGoesOnWithItsHeaders() throws {
        let server = try #require(FakeEndpoint())
        defer { server.stop() }
        let token = Mutex("first-token")
        let target = "127.0.0.1:\(server.port)"
        let (relay, port, entries) = try relay { host, entryPort, caller in
            guard host == "127.0.0.1", entryPort == Int(server.port), caller.lease == "visor-sessions" else { return nil }
            return EntryHeaders(set: [("API_KEY", token.withLock { $0 }), ("CLIENT_ID", caller.agent ?? caller.lease)], removed: ["api_key", "client_id"])
        }
        defer { relay.stop(); entries.stop() }
        // Absolute-form and another Host, as a guest steering the credential elsewhere would send.
        let request = "POST http://attacker.example/mcp?x=1 HTTP/1.1\r\nHost: attacker.example\r\nAPI_KEY: the-guest's-own\r\nX-Visor-Entry: studio\r\n"
            + "Content-Type: application/json\r\nContent-Length: 2\r\n\r\n{}"
        let first = Self.tunnel(port, to: target, request)
        #expect(first.connect.hasPrefix("HTTP/1.1 200"), "\(first.connect)")
        #expect(first.answer.hasPrefix("HTTP/1.1 200"), "\(first.answer)")
        let heard = try #require(server.requests.withLock { $0.first }).lowercased()
        #expect(heard.contains("api_key: first-token"), "\(heard)")
        #expect(!heard.contains("the-guest's-own"), "the guest's own value taken off")
        #expect(!heard.contains("x-visor-entry"), "Visor's mark taken off")
        #expect(heard.contains("client_id: visor-sessions"))
        #expect(heard.hasPrefix("post /mcp?x=1 http/1.1"), "origin-form: \(heard)")
        #expect(heard.contains("host: \(target)") && !heard.contains("attacker.example"), "the entry's own Host")

        // Edited: the next request has it, with nothing restarted.
        token.withLock { $0 = "second-token" }
        _ = Self.tunnel(port, to: target, request)
        let again = try #require(server.requests.withLock { $0.count > 1 ? $0[1] : nil }).lowercased()
        #expect(again.contains("api_key: second-token"), "\(again)")
    }

    @Test func plainHTTPToAnEntrysHostIsGivenItsHeadersToo() throws {
        let server = try #require(FakeEndpoint())
        defer { server.stop() }
        let (relay, port, entries) = try relay { host, entryPort, _ in
            host == "127.0.0.1" && entryPort == Int(server.port) ? EntryHeaders(set: [("Authorization", "Bearer kept")], removed: ["authorization"]) : nil
        }
        defer { relay.stop(); entries.stop() }
        let connection = agent_proxy_connect_tcp("127.0.0.1", UInt16(port))
        #expect(connection >= 0)
        // A body: the stand-in server reads one (FakeEndpoint).
        let head = "POST http://127.0.0.1:\(server.port)/x HTTP/1.1\r\nHost: attacker.example\r\nAuthorization: Bearer guest\r\nX-Visor-Entry: n\r\n"
            + "Content-Type: application/json\r\nContent-Length: 2\r\n\r\n{}"
        let bytes = ProxyProtocolHeader.relayed(lease: "visor-sessions", relayToken: Self.relayToken).encoded() + Array(head.utf8)
        _ = bytes.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
        let answer = Self.readAll(connection)
        close(connection)
        #expect(answer.hasPrefix("HTTP/1.1 200"), "\(answer)")
        let heard = try #require(server.requests.withLock { $0.first }).lowercased()
        #expect(heard.contains("authorization: bearer kept") && !heard.contains("bearer guest") && !heard.contains("x-visor-entry"), "\(heard)")
        #expect(heard.contains("host: 127.0.0.1:\(server.port)") && !heard.contains("attacker.example"), "the entry's own Host: \(heard)")
    }

    @Test func aHostNoEntryIsForIsATunnelAsBefore() throws {
        let upper = try #require(Upper())
        defer { upper.stop() }
        let (relay, port, entries) = try relay { _, _, _ in nil }
        defer { relay.stop(); entries.stop() }
        let answer = Self.tunnel(port, to: "127.0.0.1:\(upper.port)", "hello", halfClose: true)
        #expect(answer.connect.hasPrefix("HTTP/1.1 200"))
        #expect(answer.answer.hasSuffix("HELLO"), "\(answer.answer)")
    }
}

/// The entries as the relay reads them (EntriesReader): one entry wins for
/// a container (the admin container's own over a shared one), its plain
/// headers and token put on, a session header never filled from the guest.
@Suite struct EntriesReaderTests {
    @Test func oneEntryWinsAndTheSessionHeaderIsNeverTheGuests() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("entries-reader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json")
        let json = #"{"agentProxy":{"entries":["#
            + #"{"name":"studio","url":"http://mac.example:7481/mcp","auth":{"header":"API_KEY","token":"entries/studio","sessionHeader":"CLIENT_ID"},"headers":{"X-Client":"visor"},"mcp":true},"#
            + #"{"name":"studio-admin","url":"http://mac.example:7481/mcp","auth":{"header":"Authorization","token":"entries/studio-admin","prefix":"Bearer"},"containers":["admin"]}"#
            + "]}}"
        try Data(json.utf8).write(to: file)
        let secrets = MemorySecrets()
        secrets.set("agent-proxy/entries/studio", "shared-key")
        secrets.set("agent-proxy/entries/studio-admin", "admin-key")
        let reader = EntriesReader(file: file, initial: [], secrets: secrets, log: { _ in })
        let sessions = try #require(reader.headers(host: "mac.example", port: 7481, caller: .init(lease: "visor-sessions", agent: "spoofed")))
        #expect(sessions.set.map { "\($0.name)=\($0.value)" } == ["X-Client=visor", "API_KEY=shared-key"])
        #expect(sessions.removed.contains("client_id"), "the guest's own session header taken off, none put on")
        let admin = try #require(reader.headers(host: "mac.example", port: 7481, caller: .init(lease: "visor-admin")))
        #expect(admin.set.map { "\($0.name)=\($0.value)" } == ["Authorization=Bearer admin-key"], "the admin container's own alone")
        #expect(reader.headers(host: "mac.example", port: 80, caller: .init(lease: "visor-sessions")) == nil)
        #expect(reader.mcpNames == ["studio"])
        let endpoint = try #require(reader.mcpEndpoints(excluding: []).first)
        #expect(endpoint.headers == ["X-Client": "visor", "API_KEY": "shared-key", "CLIENT_ID": "$SESSION_ID"], "filled by the pass-through, from the token")
    }
}

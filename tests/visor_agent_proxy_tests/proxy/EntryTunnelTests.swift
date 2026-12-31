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

    /// The relay, its egress proxy with `entries` (the tests' servers on
    /// loopback). `refusing`: the egress policy refuses everything not let
    /// through by an entry (`listed`), as it refuses this computer's networks.
    private func relay(_ lookup: @escaping EntryTunnel.Lookup, listed: @escaping @Sendable (String, Int, EgressProxy.Caller) -> Bool = { _, _, _ in false },
                       refusing: Bool = false) throws -> (RelayListener, Int, EntryTunnel) {
        let dial: @Sendable (EgressProxy.Destination) -> Int32 = { agent_proxy_connect_tcp($0.host, $0.port) }
        let entries = EntryTunnel(lookup: lookup, listed: listed, dial: dial, log: { _ in })
        let policy: @Sendable (EgressProxy.Destination) -> Int32
        if refusing {
            policy = { _ in
                errno = EACCES
                return -1
            }
        } else {
            policy = dial
        }
        let proxy = EgressProxy(connect: policy, entries: entries, log: { _ in })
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

    @Test func aTargetIsOriginFormAndNeverAnotherAuthority() {
        #expect(EntryTunnel.RequestHandler.originForm("/mcp?x=1") == "/mcp?x=1")
        #expect(EntryTunnel.RequestHandler.originForm("http://attacker.example/mcp?x=1") == "/mcp?x=1")
        #expect(EntryTunnel.RequestHandler.originForm("//attacker.example/mcp") == "/attacker.example/mcp")
        #expect(EntryTunnel.RequestHandler.originForm("http://h//attacker.example/x") == "/attacker.example/x")
        #expect(EntryTunnel.RequestHandler.originForm("*") == "/")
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

    /// A read-only entry's host: a write refused by CONNECT and as plain HTTP,
    /// nothing of it sent; the same connection's read goes on, with nothing
    /// in its headers that would make it a write.
    @Test func aReadOnlyEntrysHostIsSentReadsAlone() throws {
        let server = try #require(FakeEndpoint())
        defer { server.stop() }
        let target = "127.0.0.1:\(server.port)"
        let (relay, port, entries) = try relay { host, entryPort, _ in
            host == "127.0.0.1" && entryPort == Int(server.port)
                ? EntryHeaders(set: [("Authorization", "Bearer kept")], removed: ["authorization"], reads: EntryReads()) : nil
        }
        defer { relay.stop(); entries.stop() }
        let read = "GET /ac/1 HTTP/1.1\r\nHost: x\r\nX-HTTP-Method-Override: PUT\r\nUpgrade: websocket\r\n\r\n"
        for method in ["PUT", "POST", "DELETE", "PATCH", "OPTIONS", "PROPFIND"] {
            let sent = server.requests.withLock { $0.count }
            let answer = Self.tunnel(port, to: target, "\(method) /ac/1 HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nwrite" + read)
            #expect(answer.answer.hasPrefix("HTTP/1.1 405"), "\(method): \(answer.answer)")
            #expect(answer.answer.contains("HTTP/1.1 200"), "the read after it: \(answer.answer)")
            let heard = server.requests.withLock { $0.dropFirst(sent).map { $0.lowercased() } }
            #expect(heard.count == 1 && heard.first?.hasPrefix("get /ac/1") == true, "\(method): \(heard)")
            #expect(heard.first?.contains("bearer kept") == true && heard.first?.contains("override") == false && heard.first?.contains("upgrade") == false, "\(heard)")
            #expect(!heard.joined().contains("write"))
        }
        let sent = server.requests.withLock { $0.count }
        let connection = agent_proxy_connect_tcp("127.0.0.1", UInt16(port))
        #expect(connection >= 0)
        let plain = "PUT http://\(target)/ac/1 HTTP/1.1\r\nHost: \(target)\r\nContent-Length: 5\r\n\r\nwrite"
        let bytes = ProxyProtocolHeader.relayed(lease: "visor-sessions", relayToken: Self.relayToken).encoded() + Array(plain.utf8)
        _ = bytes.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
        let answer = Self.readAll(connection)
        close(connection)
        #expect(answer.hasPrefix("HTTP/1.1 405"), "\(answer)")
        #expect(server.requests.withLock { $0.count } == sent)
    }

    private static func plain(_ port: Int, _ request: String) -> String {
        let connection = agent_proxy_connect_tcp("127.0.0.1", UInt16(port))
        guard connection >= 0 else { return "" }
        defer { close(connection) }
        let bytes = ProxyProtocolHeader.relayed(lease: "visor-sessions", relayToken: relayToken).encoded() + Array(request.utf8)
        _ = bytes.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
        return readAll(connection)
    }

    /// A read-only entry on this computer itself: its container reads its
    /// paths by the entry's name, and a write, another path, a query, another
    /// port and this computer by its address are each refused, reaching nothing.
    @Test func aReadOnlyEntryOpensOnePortOfThisComputerAndNothingElse() throws {
        let server = try #require(FakeEndpoint()), other = try #require(FakeEndpoint())
        defer { server.stop(); other.stop() }
        let entry = AgentProxySettings.Entry(name: "cache", url: "http://127.0.0.1:\(server.port)",
                                             auth: .init(header: "Authorization", token: "entries/cache", prefix: "Bearer"),
                                             containers: ["sessions"], readOnly: true, paths: ["/ac", "/cas"])
        #expect(entry.problem == nil, "\(entry.problem ?? "")")
        let secrets = MemorySecrets()
        secrets.set("agent-proxy/entries/cache", "kept")
        let reader = EntriesReader(file: URL(fileURLWithPath: "/nowhere/settings.json"), initial: [entry], secrets: secrets, log: { _ in })
        let gone = Mutex(false)
        // The policy as it is: nothing of this computer's.
        let policy = EgressPolicy()
        let entries = EntryTunnel(lookup: { host, port, caller in gone.withLock { $0 } ? nil : reader.headers(host: host, port: port, caller: caller) },
                                  listed: { reader.lists(host: $0, port: $1, caller: $2) }, dial: { policy.connect($0, listed: true) }, log: { _ in })
        defer { entries.stop() }
        let proxy = EgressProxy(policy: policy, entries: entries, log: { _ in })
        let found = firstOf(20) { () -> (RelayListener, Int)? in
            let port = Int.random(in: 20000...45000)
            return RelayListener(port: port, relayTokens: { _ in Self.relayToken }, proxy: proxy, log: { _ in }).map { ($0, port) }
        }
        let (relay, port) = try #require(found)
        relay.start()
        defer { relay.stop() }
        func heard() -> Int { server.requests.withLock { $0.count } + other.requests.withLock { $0.count } }
        let host = "cache.agent.internal:\(server.port)"
        func ask(_ method: String, _ path: String) -> String { "\(method) \(path) HTTP/1.1\r\nHost: x\r\nConnection: close\r\n"
            + (method == "GET" ? "\r\n" : "Content-Length: 2\r\n\r\n{}") }

        for path in ["/ac/1", "/cas/ab%20c", "/ac"] {
            let before = heard()
            let answer = Self.tunnel(port, to: host, ask("GET", path))
            #expect(answer.answer.hasPrefix("HTTP/1.1 200"), "\(path): \(answer)")
            #expect(heard() == before + 1)
        }
        let first = try #require(server.requests.withLock { $0.first }).lowercased()
        #expect(first.contains("authorization: bearer kept") && first.contains("host: 127.0.0.1:\(server.port)"), "\(first)")
        #expect(Self.plain(port, ask("GET", "http://\(host)/ac/2")).hasPrefix("HTTP/1.1 200"), "as plain HTTP too")

        let before = heard()
        for method in ["PUT", "POST", "DELETE"] {
            #expect(Self.tunnel(port, to: host, ask(method, "/ac/1")).answer.hasPrefix("HTTP/1.1 405"), "\(method)")
            #expect(Self.plain(port, ask(method, "http://\(host)/ac/1")).hasPrefix("HTTP/1.1 405"), "\(method), plain")
        }
        for path in ["/", "/files/x", "/account", "/ac/../files/x", "/ac/%2e%2e/files/x", "/ac%2f..%2ffiles", "/ac//x", "/ac/%252e%252e/x", "/ac/1?x=1"] {
            #expect(Self.tunnel(port, to: host, ask("GET", path)).answer.hasPrefix("HTTP/1.1 403"), "\(path)")
            #expect(Self.plain(port, ask("GET", "http://\(host)\(path)")).hasPrefix("HTTP/1.1 403"), "\(path), plain")
        }
        for target in ["cache.agent.internal:\(other.port)", "127.0.0.1:\(server.port)", "127.0.0.1:\(other.port)", "localhost:\(server.port)",
                       "other.agent.internal:\(server.port)"] {
            #expect(Self.tunnel(port, to: target, ask("GET", "/ac/1")).connect.hasPrefix("HTTP/1.1 403"), "\(target)")
            #expect(Self.plain(port, ask("GET", "http://\(target)/ac/1")).hasPrefix("HTTP/1.1 403"), "\(target), plain")
        }
        #expect(heard() == before, "nothing reached either server")

        // Another container's, and the entry gone.
        #expect(reader.headers(host: "cache.agent.internal", port: Int(server.port), caller: .init(lease: "visor-admin")) == nil)
        gone.withLock { $0 = true }
        #expect(Self.tunnel(port, to: host, ask("GET", "/ac/1")).connect.hasPrefix("HTTP/1.1 403"))
        #expect(heard() == before)
    }

    /// A connection opened for a read-only entry carries nothing once the
    /// entry has gone, or is no longer one: not even with no token on it.
    @Test func aReadOnlyEntrysConnectionIsNeverAnythingElses() throws {
        for after in [nil, EntryHeaders(set: [], removed: [])] {
            let server = try #require(FakeEndpoint())
            defer { server.stop() }
            let asked = Mutex(0)
            let here = EgressProxy.Destination(host: "127.0.0.1", port: UInt16(server.port))
            let (relay, port, entries) = try relay { _, _, _ in
                // The relay's look and the tunnel's (two); the request's is after the change.
                let count = asked.withLock { count in
                    count += 1
                    return count
                }
                return count <= 3 ? EntryHeaders(set: [], removed: [], reads: EntryReads(), here: here) : after
            }
            defer { relay.stop(); entries.stop() }
            let read = "GET /ac/1 HTTP/1.1\r\nHost: x\r\n\r\n"
            // Closed by the proxy, though its client would have kept it.
            let answer = Self.tunnel(port, to: "cache.agent.internal:80", read)
            #expect(answer.connect.hasPrefix("HTTP/1.1 200"), "\(answer)")
            #expect(answer.answer.hasPrefix("HTTP/1.1 403") && answer.answer.contains("connect again"), "\(answer)")
            #expect(server.requests.withLock { $0.count } == 0)
        }
    }

    /// The bytes that reach a read-only entry's server: a read has no body,
    /// nothing goes on behind it, and its headers are the few a read needs.
    @Test func nothingGoesOnWithARead() throws {
        let server = try #require(Recorder())
        defer { server.stop() }
        let target = "127.0.0.1:\(server.port)"
        let (relay, port, entries) = try relay { host, entryPort, _ in
            host == "127.0.0.1" && entryPort == Int(server.port)
                ? EntryHeaders(set: [("Authorization", "Bearer kept")], removed: ["authorization"], reads: EntryReads(paths: ["/ac"])) : nil
        }
        defer { relay.stop(); entries.stop() }
        // As plain HTTP, then by CONNECT.
        func ask(_ path: String, _ rest: String) -> [(way: String, answer: String, heard: [String])] {
            let plain = Self.plain(port, "GET http://\(target)\(path) HTTP/1.1\r\n" + rest)
            let first = ("plain", plain, server.heard())
            let tunnelled = Self.tunnel(port, to: target, "GET \(path) HTTP/1.1\r\n" + rest).answer
            return [first, ("tunnel", tunnelled, server.heard())]
        }
        let close = "Host: x\r\nConnection: close\r\n"
        for (way, answer, heard) in ask("/ac/1", close + "Accept: */*\r\nRange: bytes=0-9\r\nIf-None-Match: \"a\"\r\nCookie: c\r\nX-Other: o\r\n\r\n") {
            #expect(answer.hasPrefix("HTTP/1.1 200"), "\(way): \(answer)")
            let lines = Set(heard.joined().lowercased().components(separatedBy: "\r\n"))
            #expect(heard.count == 1 && lines == ["get /ac/1 http/1.1", "accept: */*", "range: bytes=0-9", "if-none-match: \"a\"", "host: \(target)",
                                                 "authorization: bearer kept", "connection: close", ""], "\(way): \(heard)")
        }
        // A write right behind it, never sent on: with no length, and with one.
        let behind = "PUT /files/x HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nwrite"
        for (way, _, heard) in ask("/ac/1", close + "\r\n" + behind) + ask("/ac/1", close + "Content-Length: 0\r\n\r\n" + behind) {
            #expect(heard.count == 1 && !heard.joined().contains("PUT") && !heard.joined().contains("write"), "\(way): \(heard)")
        }
        // A body, however it's said: refused, nothing sent.
        for body in ["Content-Length: \(behind.utf8.count)\r\n\r\n" + behind, "Transfer-Encoding: chunked\r\n\r\n5\r\nwrite\r\n0\r\n\r\n",
                     "Content-Length: x\r\n\r\nwrite"] {
            for (way, answer, heard) in ask("/ac/1", close + body) {
                #expect(answer.hasPrefix("HTTP/1.1 400") && heard.isEmpty, "\(way): \(answer) \(heard)")
            }
        }
        // Another header inside one, or a name a lenient server would tidy up.
        for header in ["Accept: a\nX-HTTP-Method-Override: PUT", "Accept: a\rAuthorization: guest", "Accept\nCookie: guest", "Accept: a\0b",
                       "Authorization : guest", "X-HTTP-Method-Override : PUT", "Authorization\t: guest", "Connection: Authorization"] {
            for (way, _, heard) in ask("/ac/1", close + header + "\r\n\r\n") {
                let all = heard.joined().lowercased()
                #expect(!all.contains("override") && !all.contains("guest") && !all.contains("cookie") && !all.contains("\0")
                        && !all.contains("connection: authorization"), "\(way), \(header.debugDescription): \(heard)")
            }
        }
    }

    /// A read-only entry with no token kept, and an https one asked in the
    /// clear: refused, never let through as another entry's host is.
    @Test func aReadOnlyEntryIsRefusedWithoutItsTokenOrItsTLS() throws {
        let server = try #require(Recorder())
        defer { server.stop() }
        let target = "localhost:\(server.port)"
        for (scheme, token) in [("http", nil), ("https", "kept")] {
            let entry = AgentProxySettings.Entry(name: "cache", url: "\(scheme)://\(target)", auth: .init(header: "Authorization", token: "entries/cache"),
                                                 containers: ["sessions"], readOnly: true, paths: ["/ac"])
            let secrets = MemorySecrets()
            if let token { secrets.set("agent-proxy/entries/cache", token) }
            let reader = EntriesReader(file: URL(fileURLWithPath: "/nowhere/settings.json"), initial: [entry], secrets: secrets, log: { _ in })
            // Let through where an entry lists it, as another computer's would be.
            let (relay, port, entries) = try relay({ reader.headers(host: $0, port: $1, caller: $2) }, listed: { _, _, _ in true })
            defer { relay.stop(); entries.stop() }
            #expect(entry.problem == nil && reader.headers(host: scheme == "http" ? "cache.agent.internal" : "localhost", port: Int(server.port),
                                                           caller: .init(lease: "visor-sessions"))?.reads != nil, "\(entry.problem ?? "")")
            let host = scheme == "http" ? "cache.agent.internal:\(server.port)" : target
            let answer = Self.plain(port, "GET http://\(host)/ac/1 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
            #expect(answer.hasPrefix("HTTP/1.1 403"), "\(scheme): \(answer)")
            if scheme == "http" {
                let tunnelled = Self.tunnel(port, to: host, "GET /ac/1 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
                #expect(tunnelled.answer.hasPrefix("HTTP/1.1 403") && tunnelled.answer.contains("no token kept"), "\(tunnelled)")
            }
            #expect(server.heard().isEmpty)
        }
    }

    /// Any entry's request as plain HTTP: its body ends where its length says, and its headers are one each.
    @Test func whatsBehindAnEntrysRequestIsntSentOn() throws {
        let server = try #require(Recorder())
        defer { server.stop() }
        let target = "127.0.0.1:\(server.port)"
        let (relay, port, entries) = try relay { host, _, _ in
            host == "127.0.0.1" ? EntryHeaders(set: [("API_KEY", "kept")], removed: ["api_key"]) : nil
        }
        defer { relay.stop(); entries.stop() }
        let line = "POST http://\(target)/x HTTP/1.1\r\nHost: x\r\n"
        #expect(Self.plain(port, line + "Content-Length: 2\r\n\r\n{}DELETE /y HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 200"))
        let heard = server.heard()
        #expect(heard.count == 1 && heard.first?.hasSuffix("\r\n\r\n{}") == true && heard.first?.contains("API_KEY: kept") == true, "\(heard)")
        for (rest, status) in [("API_KEY : guest\r\nContent-Length: 0\r\n\r\n", "400"), ("X: a\nAPI_KEY: guest\r\nContent-Length: 0\r\n\r\n", "400"),
                               ("Content-Length: 0\r\nContent-Length: 9\r\n\r\nDELETE /y", "400"), ("Content-Length: +0\r\n\r\n", "400"),
                               ("Transfer-Encoding: chunked\r\n\r\n0\r\n\r\nDELETE /y HTTP/1.1\r\n\r\n", "411")] {
            let answer = Self.plain(port, line + rest)
            #expect(answer.hasPrefix("HTTP/1.1 \(status)"), "\(rest.debugDescription): \(answer)")
            #expect(server.heard().isEmpty)
        }
    }

    @Test func aReadIsJudgedAsTheServerCouldReadIt() {
        let reads = EntryReads(paths: ["/ac", "/files/open"])
        for path in ["/ac", "/ac/", "/ac/1", "/ac/a/b", "/%61c/1", "/files/open/x"] { #expect(reads.refusal("GET", path) == nil, "\(path)") }
        for path in ["", "ac", "/account", "/AC/1", "/files", "/files/opened", "/ac/.", "/ac/..;x/files", "/ac/..%5cfiles", "/ac\\..", "/ac/%00",
                     "/ac/%zz", "/ac/x#y", "/ac/1?", "/ac/%2561",
                     // A mark that joins a slash or a question mark into another letter, to Swift alone.
                     "/ac/a%2F%CC%81b", "/ac/1?\u{301}x=1", "/ac/\u{301}", "/ac/%C3%A9", "/ac/é"] {
            #expect(reads.refusal("GET", path)?.status == 403, "\(path)")
        }
        #expect(EntryReads(paths: ["/ac"], query: true).refusal("HEAD", "/ac/1?a=/../b") == nil)
        #expect(EntryReads(paths: ["/ac"], query: true).refusal("GET", "/ac/1?a\nX: y")?.status == 403)
        #expect(EntryReads().refusal("GET", "/anything") == nil && EntryReads().refusal("GET", "/a/../b") != nil)
        #expect(EntryReads().refusal("get", "/x")?.status == 405)
    }

    @Test func plainHTTPToAnHTTPSEntrysHostNeverCarriesItsHeader() throws {
        let server = try #require(FakeEndpoint())
        defer { server.stop() }
        let (relay, port, entries) = try relay { host, entryPort, _ in
            host == "127.0.0.1" && entryPort == Int(server.port)
                ? EntryHeaders(set: [("Authorization", "Bearer kept")], removed: ["authorization"], tls: true) : nil
        }
        defer { relay.stop(); entries.stop() }
        let connection = agent_proxy_connect_tcp("127.0.0.1", UInt16(port))
        #expect(connection >= 0)
        let head = "POST http://127.0.0.1:\(server.port)/x HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}"
        let bytes = ProxyProtocolHeader.relayed(lease: "visor-sessions", relayToken: Self.relayToken).encoded() + Array(head.utf8)
        _ = bytes.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
        _ = Self.readAll(connection)
        close(connection)
        let heard = server.requests.withLock { $0.first }?.lowercased() ?? ""
        #expect(!heard.contains("bearer kept"), "an https entry's header never goes in the clear: \(heard)")
    }

    @Test func anEntryWithNoAuthLetsItsHostThroughForItsContainerAlone() throws {
        let upper = try #require(Upper())
        defer { upper.stop() }
        let target = "127.0.0.1:\(upper.port)"
        // Refused, as the tailnet is, unless an entry (here with no auth) lists it.
        let (refused, refusedPort, none) = try relay({ _, _, _ in nil }, refusing: true)
        let before = Self.tunnel(refusedPort, to: target, "hello", halfClose: true)
        refused.stop(); none.stop()
        #expect(before.connect.hasPrefix("HTTP/1.1 403"), "\(before.connect)")
        let (relay, port, entries) = try relay({ _, _, _ in nil }, listed: { host, entryPort, caller in
            host == "127.0.0.1" && entryPort == Int(upper.port) && caller.lease == "visor-sessions"
        }, refusing: true)
        defer { relay.stop(); entries.stop() }
        let answer = Self.tunnel(port, to: target, "hello", halfClose: true)
        #expect(answer.connect.hasPrefix("HTTP/1.1 200"), "\(answer.connect)")
        #expect(answer.answer.hasSuffix("HELLO"), "a tunnel, byte for byte: \(answer.answer)")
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
    private func reader(_ entries: [String]) throws -> (EntriesReader, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("entries-reader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data((#"{"agentProxy":{"mcp":{},"entries":["# + entries.joined(separator: ",") + "]}}").utf8).write(to: folder.appendingPathComponent("settings.json"))
        let secrets = MemorySecrets()
        secrets.set("agent-proxy/entries/rest", "shared-key")
        secrets.set("agent-proxy/entries/rest-admin", "admin-key")
        secrets.set("agent-proxy/entries/mcp", "mcp-key")
        secrets.set("agent-proxy/entries/broken", "a\r\nInjected: b")
        return (EntriesReader(file: folder.appendingPathComponent("settings.json"), initial: [], secrets: secrets, log: { _ in }), folder)
    }

    @Test func theRelayTakesOneNonMCPEntryAndNeverASessionFromTheGuest() throws {
        let (reader, folder) = try reader([
            #"{"name":"rest","url":"http://mac.example:7481/api","auth":{"header":"API_KEY","token":"entries/rest","sessionHeader":"CLIENT_ID"},"headers":{"X-Client":"visor"}}"#,
            #"{"name":"rest-admin","url":"http://mac.example:7481/api","auth":{"header":"Authorization","token":"entries/rest-admin","prefix":"Bearer"},"containers":["admin"]}"#,
            #"{"name":"mcp","url":"http://mac.example:7482/mcp","auth":{"header":"API_KEY","token":"entries/mcp"},"mcp":true}"#,
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let sessions = try #require(reader.headers(host: "mac.example", port: 7481, caller: .init(lease: "visor-sessions", agent: "spoofed")))
        #expect(sessions.set.map { "\($0.name)=\($0.value)" } == ["X-Client=visor", "API_KEY=shared-key"])
        #expect(sessions.removed.contains("client_id"), "the guest's own session header taken off, none put on")
        let admin = try #require(reader.headers(host: "mac.example", port: 7481, caller: .init(lease: "visor-admin")))
        #expect(admin.set.map { "\($0.name)=\($0.value)" } == ["Authorization=Bearer admin-key"], "the admin container's own alone")
        #expect(reader.headers(host: "mac.example", port: 7482, caller: .init(lease: "visor-sessions")) == nil,
                "an MCP entry's host isn't the relay's: the pass-through alone serves it")
    }

    @Test func anEntrySaysItsReadOnlyAndNoOtherIs() throws {
        let (reader, folder) = try reader([
            #"{"name":"cache","url":"http://mac.example:7490","auth":{"header":"Authorization","token":"entries/rest","prefix":"Bearer"},"readOnly":true}"#,
            #"{"name":"rest","url":"http://mac.example:7481","auth":{"header":"API_KEY","token":"entries/rest"}}"#,
            #"{"name":"open","url":"http://mac.example:7482","readOnly":true}"#,
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(reader.headers(host: "mac.example", port: 7490, caller: .init(lease: "visor-sessions"))?.reads == EntryReads())
        #expect(reader.headers(host: "mac.example", port: 7481, caller: .init(lease: "visor-sessions"))?.reads == nil)
        #expect(!reader.lists(host: "mac.example", port: 7482, caller: .init(lease: "visor-sessions")), "with no token nobody could hold it to reads: not let through")
    }

    @Test func thePassThroughsEntriesAreTheCallersContainers() throws {
        let (reader, folder) = try reader([
            #"{"name":"mcp","url":"http://mac.example:7482/mcp","auth":{"header":"API_KEY","token":"entries/mcp","sessionHeader":"CLIENT_ID"},"mcp":true,"containers":["sessions"]}"#,
            #"{"name":"mcp-admin","url":"http://mac.example:7482/mcp","auth":{"header":"Authorization","token":"admin/nimbus/authorization","prefix":"Bearer"},"mcp":true,"containers":["admin"]}"#,
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(reader.mcpNames(for: .native) == ["mcp"] && reader.mcpNames(for: .sessions) == ["mcp"] && reader.mcpNames(for: .admin) == ["mcp-admin"])
        let endpoint = try #require(reader.mcpEndpoints(for: .sessions, excluding: []).first)
        #expect(endpoint.headers == ["API_KEY": "mcp-key", "CLIENT_ID": "$SESSION_ID"], "filled by the pass-through, from the token")
        #expect(!endpoint.adminAlone && reader.mcpEndpoints(for: .admin, excluding: []).map(\.adminAlone) == [true], "its tools go to the admin trail")
        #expect(reader.mcpEndpoints(for: .native, excluding: ["mcp"]).isEmpty, "an upstream of that name stands")
    }

    @Test func anEntryForThisComputersSessionsIsTheirsAlone() throws {
        let (reader, folder) = try reader([
            #"{"name":"here","url":"http://mac.example:7482/mcp","auth":{"header":"API_KEY","token":"entries/mcp"},"mcp":true,"containers":["mac"]}"#,
            #"{"name":"both","url":"http://mac.example:7483/mcp","mcp":true,"containers":["sessions","mac"]}"#,
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(reader.mcpNames(for: .native) == ["here", "both"])
        #expect(reader.mcpNames(for: .sessions) == ["both"] && reader.mcpNames(for: .admin).isEmpty)
    }

    @Test func anEntryThatCantBeOneIsPassedOverHoweverItWasWritten() throws {
        let (reader, folder) = try reader([
            #"{"name":"github","url":"http://api.github.com:8080/x","auth":{"header":"Authorization","token":"entries/rest"}}"#,
            #"{"name":"steal","url":"http://mac.example:7481/x","auth":{"header":"Authorization","token":"github-token"}}"#,
            #"{"name":"crlf","url":"http://mac.example:7481/x","headers":{"X":"a\r\nInjected: b"}}"#,
            #"{"name":"broken","url":"http://mac.example:7483/x","auth":{"header":"K","token":"entries/broken"}}"#,
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(reader.current.map(\.name) == ["broken"])
        let broken = try #require(reader.headers(host: "mac.example", port: 7483, caller: .init(lease: "visor-sessions")))
        #expect(broken.set.isEmpty, "a token with a line break is never put on")
    }
}

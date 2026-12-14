// The MCP pass-through's upstreams as live configuration: a change of them
// alone is taken by the running proxy (Running.updateUpstreams), the next
// call going where it now says, nothing restarted; any other change of
// agentProxy is a restart's (differInUpstreamsAlone).

import CAgentProxyPOSIX
import Foundation
import Testing
@testable import VisorAgentProxy
@testable import VisorAgentProxyHost
import VisorServer

@Suite struct LiveUpstreamsTests {
    @Test func onlyAnUpstreamsChangeIsTakenLive() {
        let nimbus = AgentProxySettings.Upstream(name: "nimbus", url: "http://a.example:7481/nimbus", secretHeaders: ["API_KEY"])
        let base = AgentProxySettings(mcp: .init(port: 7439, upstreams: [nimbus]), relayPort: 7438)
        var moved = base
        moved.mcp?.upstreams[0].url = "http://b.example:7481/nimbus"
        #expect(AgentProxyHost.differInUpstreamsAlone(base, moved), "the url alone")
        var added = base
        added.mcp?.upstreams.append(.init(name: "other", url: "http://c.example/mcp"))
        #expect(AgentProxyHost.differInUpstreamsAlone(base, added), "one added")
        var cleared = base
        cleared.mcp?.upstreams = []
        #expect(AgentProxyHost.differInUpstreamsAlone(base, cleared), "all taken out, the pass-through still there")
        var port = moved
        port.mcp?.port = 7440
        #expect(!AgentProxyHost.differInUpstreamsAlone(base, port), "its port: a restart's")
        var relay = moved
        relay.relayPort = 7441
        #expect(!AgentProxyHost.differInUpstreamsAlone(base, relay), "the relay too")
        #expect(!AgentProxyHost.differInUpstreamsAlone(base, base), "nothing changed")
        #expect(!AgentProxyHost.differInUpstreamsAlone(nil, base), "agent-proxy made")
        #expect(!AgentProxyHost.differInUpstreamsAlone(AgentProxySettings(relayPort: 7438), AgentProxySettings(mcp: .init(), relayPort: 7438)),
                "the pass-through added")
    }

    @Test func theNextCallGoesWhereTheUpstreamNowSaysWithNoRestart() throws {
        let first = try #require(FakeEndpoint())
        defer { first.stop() }
        let second = try #require(FakeEndpoint())
        defer { second.stop() }
        let secrets = MemorySecrets()
        secrets.set("agent-proxy/mcp/token", "sessions-token")
        secrets.set("agent-proxy/mcp/nimbus/api_key", "nimbus-secret")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("live-upstreams-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let places = AgentProxyHost.Places(dataDirectory: folder)
        var running: AgentProxyHost.Running?
        var port = 0
        for _ in 0..<20 where running == nil {
            port = Int.random(in: 20000...45000)
            let settings = AgentProxySettings(mcp: .init(port: port, upstreams: [.init(name: "nimbus", url: "http://127.0.0.1:\(first.port)/mcp",
                                                                                     secretHeaders: ["API_KEY"])]))
            running = AgentProxyHost.start(settings, places: places, secrets: secrets, version: "test", log: { _ in })
            if running?.complete == false { running = nil }
        }
        let proxy = try #require(running)
        defer { proxy.stop() }
        let body = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
        func ask() -> String {
            let connection = agent_proxy_connect_tcp("127.0.0.1", UInt16(port))
            guard connection >= 0 else { return "" }
            defer { close(connection) }
            let request = "POST /mcp/nimbus HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n"
                + "X-Visor-Proxy: sessions-token\r\n\r\n" + body
            _ = Array(request.utf8).withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
            var answer = Data()
            var buffer = [UInt8](repeating: 0, count: 16 << 10)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(connection, $0.baseAddress, $0.count) }
                if count <= 0 { break }
                answer.append(contentsOf: buffer[0..<count])
            }
            return String(decoding: answer, as: UTF8.self)
        }
        #expect(ask().hasPrefix("HTTP/1.1 200"))
        #expect(first.requests.withLock { $0.count } == 1 && second.requests.withLock { $0.isEmpty })

        // Moved, live: the same proxy (its listener and port), the next call to the second, with the secret header still.
        let lines = Lines()
        #expect(proxy.updateUpstreams([.init(name: "nimbus", url: "http://127.0.0.1:\(second.port)/mcp", secretHeaders: ["API_KEY"])],
                                      log: { lines.add($0) }))
        #expect(proxy.servedUpstreams.map(\.url) == ["http://127.0.0.1:\(second.port)/mcp"])
        #expect(lines.all.contains { $0.contains("changed, live") && $0.contains("/mcp/nimbus") })
        #expect(ask().hasPrefix("HTTP/1.1 200"))
        #expect(first.requests.withLock { $0.count } == 1, "the first upstream isn't called again")
        let heard = try #require(second.requests.withLock { $0.first })
        #expect(heard.lowercased().contains("api_key: nimbus-secret"), "\(heard)")

        // Taken out: no upstream of that name, answered here.
        proxy.updateUpstreams([], log: { _ in })
        #expect(ask().hasPrefix("HTTP/1.1 404"))
        #expect(second.requests.withLock { $0.count } == 1)
    }
}

// agent-proxy's MCP upstreams through the settings API
// (VisorServer+AgentProxyUpstreams) and the command line (UpstreamCommand):
// set field by field, kept in settings.json, told to the host at once
// (agentProxyChanged), refused with why when they can't be, and never a
// secret's value said.

import Foundation
import Synchronization
import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class AgentProxyUpstreamsTests {
    private var server: VisorServer!
    private var root: URL!
    private let secrets = MemorySecrets()

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-upstreams-tests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = secrets
        server = VisorServer(port: ServerTestCase.freePort())
        server.password = "pw"
    }

    isolated deinit {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func call(_ method: String, _ path: String, body: String = "") async -> HTTPResponse {
        let request = HTTPRequest(method: method, path: path, headers: ["authorization": "Bearer pw"], body: body, trusted: false)
        return await withCheckedContinuation { done in
            server.route(request) { done.resume(returning: $0) }
        }
    }

    private func object(_ response: HTTPResponse) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(response.body.utf8))) as? [String: Any] ?? [:]
    }

    private var kept: [AgentProxySettings.Upstream] { ServerSettings.kept(at: VisorServer.settingsURL).agentProxy?.mcp?.upstreams ?? [] }

    @Test func anUpstreamIsMadeChangedFieldByFieldAndTakenOut() async throws {
        var told: [AgentProxySettings?] = []
        server.agentProxyChanged = { told.append($0) }

        let missing = await call("PUT", "/api/agent-proxy/upstreams/nimbus", body: #"{"secretHeaders":["API_KEY"]}"#)
        #expect(missing.status == 400 && missing.body.contains("give its url"), "a new one needs its url")

        let made = await call("PUT", "/api/agent-proxy/upstreams/nimbus",
                              body: #"{"url":"http://mac-a.example:7481/nimbus","headers":{"CLIENT_ID":"$SESSION_ID"},"secretHeaders":["API_KEY"]}"#)
        #expect(made.status == 200, "\(made.body)")
        #expect(kept == [AgentProxySettings.Upstream(name: "nimbus", url: "http://mac-a.example:7481/nimbus", headers: ["CLIENT_ID": "$SESSION_ID"],
                                                     secretHeaders: ["API_KEY"])])
        #expect(server.settings.agentProxy?.mcp?.port == AgentProxySettings.MCP.defaultPort, "the pass-through made, at its usual port")
        #expect(told.last??.mcp?.upstreams.first?.url == "http://mac-a.example:7481/nimbus", "told to the host at once")
        #expect((object(made)["secretsKept"] as? [String]) == [], "its secret isn't kept yet")

        // The url alone: the rest kept; the secret, once kept, said as kept, never its value.
        secrets.set("agent-proxy/mcp/nimbus/api_key", "very-secret-key")
        let moved = await call("PUT", "/api/agent-proxy/upstreams/nimbus", body: #"{"url":"http://mac-b.example:7481/nimbus"}"#)
        #expect(moved.status == 200)
        #expect(kept.first?.url == "http://mac-b.example:7481/nimbus" && kept.first?.headers == ["CLIENT_ID": "$SESSION_ID"]
                && kept.first?.secretHeaders == ["API_KEY"])
        #expect((object(moved)["secretsKept"] as? [String]) == ["API_KEY"])
        #expect(!moved.body.contains("very-secret-key"))
        #expect(told.count == 2)

        let host = await call("PUT", "/api/agent-proxy/upstreams/nimbus", body: #"{"containerHost":"nimbus.agent.internal:7480"}"#)
        #expect(host.status == 200 && kept.first?.containerHost == "nimbus.agent.internal:7480")
        let cleared = await call("PUT", "/api/agent-proxy/upstreams/nimbus", body: #"{"containerHost":null}"#)
        #expect(cleared.status == 200 && kept.first?.containerHost == nil, "null clears it")

        let list = await call("GET", "/api/agent-proxy/upstreams")
        #expect(((object(list)["upstreams"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String } == ["nimbus"])
        #expect(!list.body.contains("very-secret-key"))
        #expect(await call("GET", "/api/agent-proxy/upstreams/nimbus").status == 200)
        #expect(await call("GET", "/api/agent-proxy/upstreams/other").status == 404)

        let removed = await call("DELETE", "/api/agent-proxy/upstreams/nimbus")
        #expect(removed.status == 200 && kept.isEmpty)
        #expect(told.last??.mcp?.upstreams == [])
        #expect(await call("DELETE", "/api/agent-proxy/upstreams/nimbus").status == 404)
    }

    @Test func whatCantBeAnUpstreamIsRefusedAndChangesNothing() async {
        var told = 0
        server.agentProxyChanged = { _ in told += 1 }
        for (path, body) in [
            ("/api/agent-proxy/upstreams/nimbus", #"{"url":"https://mac.example/nimbus"}"#),
            ("/api/agent-proxy/upstreams/nimbus", #"{"url":"mac.example:7481"}"#),
            ("/api/agent-proxy/upstreams/Nimbus", #"{"url":"http://mac.example/nimbus"}"#),
            ("/api/agent-proxy/upstreams/gh", #"{"url":"http://mac.example/mcp"}"#),
            ("/api/agent-proxy/upstreams/nimbus", #"{"url":"http://mac.example/nimbus","headers":{"X Y":"z"}}"#),
            ("/api/agent-proxy/upstreams/nimbus", #"{"url":"http://mac.example/nimbus","headers":{"X":"a\r\nInjected: b"}}"#),
            ("/api/agent-proxy/upstreams/nimbus", #"{"url":"http://mac.example/nimbus","secretHeaders":["API KEY"]}"#),
            ("/api/agent-proxy/upstreams/nimbus", #"{"url":"http://mac.example/nimbus","containerHost":"a/b"}"#),
            ("/api/agent-proxy/upstreams/nimbus", #"{"url":"http://mac.example/nimbus","port":1}"#),
            ("/api/agent-proxy/upstreams/nimbus", #"not json"#),
        ] {
            let answer = await call("PUT", path, body: body)
            #expect(answer.status == 400, "\(path) \(body): \(answer.body)")
        }
        #expect(kept.isEmpty && server.settings.agentProxy == nil && told == 0)
    }

    @Test func theCommandLineSaysTheCallAndNoSecret() async throws {
        guard case .success(let set) = UpstreamCommand.parse(["upstream-set", "nimbus", "--url=http://mac-b.example:7481/nimbus",
                                                              "--secret-header", "API_KEY", "--header=CLIENT_ID=$SESSION_ID",
                                                              "--no-container-host"]) else {
            Issue.record("upstream-set wasn't read")
            return
        }
        #expect(set.method == "PUT" && set.path == "/api/agent-proxy/upstreams/nimbus")
        let change = try #require(try? UpstreamChange.read(Data(set.body.utf8)).get())
        #expect(change == UpstreamChange(url: "http://mac-b.example:7481/nimbus", headers: ["CLIENT_ID": "$SESSION_ID"], secretHeaders: ["API_KEY"],
                                         containerHost: .some(nil)))
        guard case .success(let urlAlone) = UpstreamCommand.parse(["upstream-set", "nimbus", "--url", "http://x.example/n"]) else {
            Issue.record("--url as two words wasn't read")
            return
        }
        #expect(urlAlone.body == #"{"url":"http://x.example/n"}"#, "only what's given: the rest kept")
        #expect(try UpstreamCommand.parse(["upstreams"]).get().method == "GET")
        #expect(try UpstreamCommand.parse(["upstream-remove", "nimbus"]).get().method == "DELETE")
        for wrong in [["upstream-set"], ["upstream-set", "--url=http://x"], ["upstream-set", "nimbus", "--port=1"],
                      ["upstream-set", "nimbus", "--header=novalue"], ["upstream-set", "Nimbus", "--url=http://x"], ["upstreams", "extra"]] {
            if case .success = UpstreamCommand.parse(wrong) { Issue.record("\(wrong) was taken") }
        }

        // Run against this server: what it prints says the secret by name, kept, never its value.
        secrets.set("agent-proxy/mcp/nimbus/api_key", "very-secret-key")
        var printed: [String] = []
        var said: [String] = []
        let status = await UpstreamCommand.main(["upstream-set", "nimbus", "--url=http://mac-b.example:7481/nimbus", "--secret-header=API_KEY"],
                                                call: { method, path, body in
                                                    let answer = await self.call(method, path, body: body)
                                                    return (answer.status, answer.body)
                                                }, out: { printed.append($0) }, err: { said.append($0) })
        #expect(status == 0, "\(said)")
        #expect(printed == ["nimbus: http://mac-b.example:7481/nimbus · secret headers API_KEY (kept)"])
        #expect(!(printed + said).joined().contains("very-secret-key"))
        let refused = await UpstreamCommand.main(["upstream-set", "other", "--secret-header=X"],
                                                 call: { method, path, body in
                                                     let answer = await self.call(method, path, body: body)
                                                     return (answer.status, answer.body)
                                                 }, out: { printed.append($0) }, err: { said.append($0) })
        #expect(refused == 1 && said.last?.contains("give its url") == true)
    }
}
}

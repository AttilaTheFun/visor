// agent-proxy's entries (docs/agent-proxy-host-rules.md): what an entry is
// and which requests it's for, the MCP servers the containers are told of,
// the named upstreams of before made entries once, and the settings API and
// command line that change them live, never a token's value said.

import Foundation
import VisorProtocol
@testable import VisorServer
import Testing

extension ServerTests {
@Suite @MainActor final class AgentProxyEntriesTests {
    private typealias Entry = AgentProxySettings.Entry
    private var server: VisorServer!
    private var root: URL!
    private let secrets = MemorySecrets()

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-entries-tests-" + UUID().uuidString)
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
        return await withCheckedContinuation { done in server.route(request) { done.resume(returning: $0) } }
    }

    private func object(_ response: HTTPResponse) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(response.body.utf8))) as? [String: Any] ?? [:]
    }

    private var kept: [Entry] { ServerSettings.kept(at: VisorServer.settingsURL).agentProxy?.entries ?? [] }

    @Test func anEntryIsForItsHostPortAndContainers() {
        let studio = Entry(name: "studio", url: "http://mac-b.example.ts.net:7481/api", auth: .init(header: "API_KEY", token: "entries/studio"))
        let admin = Entry(name: "studio-admin", url: "http://mac-b.example.ts.net:7481/api",
                          auth: .init(header: "Authorization", token: "entries/studio-admin", prefix: "Bearer"), containers: ["admin"])
        let mcp = Entry(name: "tools", url: "http://mac-b.example.ts.net:7482/mcp", auth: .init(header: "API_KEY", token: "entries/tools"), mcp: true)
        let open = Entry(name: "docs", url: "https://docs.example.com/mcp", mcp: true)
        let shadow = Entry(name: "tools-direct", url: "http://mac-b.example.ts.net:7482/mcp",
                           auth: .init(header: "Authorization", token: "entries/tools-direct", prefix: "Bearer"), containers: ["admin"])
        let settings = AgentProxySettings(entries: [studio, admin, mcp, open, shadow])
        #expect(settings.entries(host: "MAC-B.example.ts.net", port: 7481, lease: AgentProxySettings.sessionsLease).map(\.name) == ["studio"])
        #expect(settings.entries(host: "mac-b.example.ts.net", port: 7481, lease: AgentProxySettings.adminLease).map(\.name) == ["studio", "studio-admin"],
                "both are the admin container's (the relay takes the one for it alone)")
        #expect(settings.entries(host: "mac-b.example.ts.net", port: 80, lease: AgentProxySettings.sessionsLease).isEmpty)
        #expect(settings.entries(host: "mac-b.example.ts.net", port: 7482, lease: AgentProxySettings.sessionsLease).isEmpty,
                "an MCP entry is never the relay's: the pass-through alone serves it")
        #expect(settings.entries(host: "mac-b.example.ts.net", port: 7482, lease: AgentProxySettings.adminLease).isEmpty,
                "nor is another entry at an MCP entry's host:port: none shadows it")
        #expect(!settings.lists(host: "mac-b.example.ts.net", port: 7482) && settings.lists(host: "mac-b.example.ts.net", port: 7481))
        // One with no auth lets its host through all the same, for its containers alone.
        let through = AgentProxySettings(entries: [Entry(name: "grants", url: "http://mac-b.example.ts.net:7480", containers: ["sessions"])])
        #expect(through.lists(host: "mac-b.example.ts.net", port: 7480, lease: AgentProxySettings.sessionsLease))
        #expect(!through.lists(host: "mac-b.example.ts.net", port: 7480, lease: AgentProxySettings.adminLease))
        #expect(through.entries(host: "mac-b.example.ts.net", port: 7480, lease: AgentProxySettings.sessionsLease).isEmpty, "nothing put on")
        #expect(settings.mcpServers(forLease: AgentProxySettings.sessionsLease)
                == ["tools": "http://mac-b.example.ts.net:7482/mcp", "docs": "https://docs.example.com/mcp"])
        #expect(admin.auth?.value("k") == "Bearer k")
        #expect(studio.problem == nil && admin.problem == nil && open.problem == nil)
        #expect(Entry(name: "numbered", url: "https://123.example.com/mcp", auth: .init(header: "API_KEY", token: "entries/numbered")).problem == nil,
                "a number in a name's other labels is a name")
        #expect(Entry(name: "secure", url: "https://mcp.example.com/mcp", auth: .init(header: "API_KEY", token: "entries/secure")).problem == nil,
                "an https host's header goes on inside agent-proxy's own TLS")
        for wrong in [Entry(name: "Studio", url: "http://a"), Entry(name: "visor", url: "http://a"), Entry(name: "a", url: "ftp://a"),
                      Entry(name: "a", url: "http://a", auth: .init(header: "API KEY", token: "entries/a")),
                      Entry(name: "a", url: "http://a", auth: .init(header: "K", token: "../x")),
                      Entry(name: "a", url: "https://10.0.0.7", auth: .init(header: "K", token: "entries/a")),
                      Entry(name: "a", url: "https://[fd00::7]:8443", auth: .init(header: "K", token: "entries/a")),
                      Entry(name: "a", url: "https://2130706433", auth: .init(header: "K", token: "entries/a")),
                      Entry(name: "a", url: "https://0x7f.0.0.1", auth: .init(header: "K", token: "entries/a")),
                      Entry(name: "a", url: "https://api.anthropic.com/v1"),
                      Entry(name: "a", url: "http://a", containers: ["somewhere"]),
                      Entry(name: "a", url: "http://a", containers: ["mac"]),
                      Entry(name: "a__b", url: "http://a", mcp: true, containers: ["mac"]),
                      Entry(name: "a", url: "http://a", auth: .init(header: "K", token: "github-token")),
                      Entry(name: "a", url: "http://a", auth: .init(header: "K", token: "claude/oauth-token")),
                      Entry(name: "a", url: "http://api.github.com:8080/x"), Entry(name: "a", url: "http://a.example:443/x"),
                      Entry(name: "a", url: "http://a", headers: ["X": "a\r\nB: c"]),
                      Entry(name: "a", url: "http://a", headers: ["Host": "elsewhere.example"]),
                      Entry(name: "a", url: "http://a", headers: ["Transfer-Encoding": "chunked"]),
                      Entry(name: "a", url: "http://a", auth: .init(header: "Content-Length", token: "entries/a")),
                      Entry(name: "a", url: "http://a", auth: .init(header: "Authorization", token: "admin/nimbus/authorization"))] {
            #expect(wrong.problem != nil, "\(wrong)")
        }
    }

    /// An MCP entry's list of sessions: kept, the owner's alone to add to or
    /// take away, shorter by the admin token too; none for `mac` or a plain address.
    @Test func onlyTheOwnerNamesTheSessionsOfAnEntry() async throws {
        let path = "/api/agent-proxy/entries/tools"
        #expect(await call("PUT", path, body: #"{"url":"http://mac-a.example:7481/mcp","mcp":true,"sessions":["s1","s2"]}"#).status == 200)
        #expect(kept.first?.sessions == ["s1", "s2"])
        #expect(object(await call("GET", path))["sessions"] as? [String] == ["s1", "s2"])
        let token = try #require(server.adminToken.reset())
        func byAdmin(_ body: String, _ method: String = "PUT", _ name: String = "tools") async -> HTTPResponse {
            let request = HTTPRequest(method: method, path: "/api/agent-proxy/entries/" + name, headers: ["authorization": "Bearer " + token], body: body, trusted: false)
            return await withCheckedContinuation { done in server.route(request) { done.resume(returning: $0) } }
        }
        #expect(await byAdmin(#"{"sessions":["s1","s3"]}"#).status == 403)
        #expect(await byAdmin(#"{"sessions":null}"#).status == 403)
        #expect(await byAdmin(#"{"sessions":["s1"]}"#).status == 200)
        #expect(await byAdmin(#"{"sessions":["s1","s2"]}"#).status == 403, "nor given back")
        #expect(await byAdmin(#"{"sessions":[]}"#).status == 200)
        #expect(kept.first?.sessions == [], "nobody's, never everyone's")
        // Nor got round: made again, moved, or by another entry at its server.
        #expect(await byAdmin("", "DELETE").status == 403)
        #expect(await byAdmin(#"{"url":"http://mac-b.example:7481/mcp"}"#).status == 403)
        #expect(await byAdmin(#"{"url":"http://MAC-A.example.:7481/other","mcp":true}"#, "PUT", "second").status == 403)
        #expect(await byAdmin(#"{"url":"http://mac-a.example:7482/mcp","mcp":true,"elsewhereOnly":true}"#, "PUT", "third").status == 200)
        #expect(await byAdmin(#"{"url":"http://mac-a.example:7481/mcp"}"#, "PUT", "third").status == 403)
        // A mark only the owner takes off.
        #expect(await byAdmin(#"{"elsewhereOnly":false}"#, "PUT", "third").status == 403)
        #expect(object(await call("GET", "/api/agent-proxy/entries/third"))["elsewhereOnly"] as? Bool == true)
        #expect(await call("PUT", "/api/agent-proxy/entries/third", body: #"{"elsewhereOnly":false}"#).status == 200)
        #expect(await byAdmin("", "DELETE", "third").status == 200, "one with no list, as before")
        #expect(await call("PUT", "/api/agent-proxy/entries/second", body: #"{"url":"http://mac-a.example:7481/other","mcp":true}"#).status == 200)
        #expect(await call("DELETE", "/api/agent-proxy/entries/second").status == 200)
        #expect(await call("PUT", path, body: #"{"containers":["sessions","mac"]}"#).body.contains("for the containers' alone"))
        #expect(await call("PUT", path, body: #"{"mcp":false}"#).status == 400)
        #expect(await call("PUT", path, body: #"{"sessions":null}"#).status == 200)
        #expect(kept.first?.sessions == nil)
        // An upstream of its name would be served with no list looked at.
        let shadowed = AgentProxySettings(mcp: .init(upstreams: [.init(name: "two", url: "http://two.example/mcp")]))
        #expect(shadowed.clash(Entry(name: "two", url: "http://two.example/mcp", mcp: true, sessions: ["s1"])) != nil)
    }

    @Test func theUpstreamsOfBeforeAreMadeEntriesOnceKeepingTheirSecretsNames() {
        var settings = ServerSettings()
        settings.agentProxy = AgentProxySettings(mcp: .init(upstreams: [
            .init(name: "nimbus", url: "http://mac-a.example.ts.net:7481/nimbus", headers: ["CLIENT_ID": "$SESSION_ID", "X-Client": "visor"],
                  secretHeaders: ["API_KEY"], withheldTools: ["delete_everything"], containerHost: "nimbus.agent.internal:7480"),
            .init(name: "two", url: "http://two.example/mcp", secretHeaders: ["A", "B"]),
        ]))
        let said = settings.migrateUpstreamsToEntries()
        #expect(said.count == 2, "\(said)")
        #expect(settings.agentProxy?.entries == [
            Entry(name: "nimbus", url: "http://mac-a.example.ts.net:7481/nimbus",
                  auth: .init(header: "API_KEY", token: "mcp/nimbus/api_key", sessionHeader: "CLIENT_ID"), headers: ["X-Client": "visor"], mcp: true,
                  withheldTools: ["delete_everything"], containerHost: "nimbus.agent.internal:7480"),
        ], "an admin key stays the pass-through's (AdminMCP): no entry is made of it")
        #expect(settings.agentProxy?.mcp?.upstreams.map(\.name) == ["two"], "nimbus goes, the pass-through serves its entry; two, with two secret headers, stays")
        #expect(settings.migrateUpstreamsToEntries().count == 1, "once: two is said again, and left")
    }

    @Test func anEntryIsMadeChangedAndTakenOutWithNoTokenSaid() async throws {
        let missing = await call("PUT", "/api/agent-proxy/entries/studio", body: #"{"mcp":true}"#)
        #expect(missing.status == 400 && missing.body.contains("give its url"))
        let made = await call("PUT", "/api/agent-proxy/entries/studio",
                              body: #"{"url":"http://mac-a.example:7481/mcp","auth":{"header":"API_KEY","token":"entries/studio"},"mcp":true}"#)
        #expect(made.status == 200, "\(made.body)")
        #expect(kept.first?.auth?.token == "entries/studio" && kept.first?.mcp == true)
        #expect(object(made)["tokenKept"] as? Bool == false)
        secrets.set("agent-proxy/entries/studio", "very-secret-key")
        let moved = await call("PUT", "/api/agent-proxy/entries/studio", body: #"{"url":"http://mac-b.example:7481/mcp"}"#)
        #expect(moved.status == 200 && kept.first?.url == "http://mac-b.example:7481/mcp" && kept.first?.auth?.header == "API_KEY", "the rest kept")
        #expect(object(moved)["tokenKept"] as? Bool == true && !moved.body.contains("very-secret-key"))
        let noAuth = await call("PUT", "/api/agent-proxy/entries/studio", body: #"{"auth":null}"#)
        #expect(noAuth.status == 200 && kept.first?.auth == nil)
        let more = await call("PUT", "/api/agent-proxy/entries/studio",
                              body: #"{"containerHost":"studio.agent.internal:7480","withheldTools":["delete_everything"],"headers":{"X-Client":"visor"}}"#)
        #expect(more.status == 200 && kept.first?.containerHost == "studio.agent.internal:7480", "\(more.body)")
        #expect(kept.first?.withheldTools == ["delete_everything"] && kept.first?.headers == ["X-Client": "visor"])
        #expect(object(more)["containerHost"] as? String == "studio.agent.internal:7480")
        #expect(await call("PUT", "/api/agent-proxy/entries/studio", body: #"{"containerHost":null}"#).status == 200 && kept.first?.containerHost == nil)
        for body in [#"{"url":"https://10.0.0.7/mcp","auth":{"header":"K","token":"entries/x"}}"#, #"{"containerHost":"a b:1"}"#,
                     #"{"headers":{"X":"a\r\nB: c"}}"#, #"{"withheldTools":"x"}"#, #"{"port":1}"#, #"{"containers":["elsewhere"]}"#, "nope"] {
            #expect(await call("PUT", "/api/agent-proxy/entries/studio", body: body).status == 400, "\(body)")
        }
        // Reads alone: with a token, and never an MCP server's.
        let token = #""auth":{"header":"Authorization","token":"entries/cache","prefix":"Bearer"}"#
        let cache = await call("PUT", "/api/agent-proxy/entries/cache", body: #"{"url":"http://mac-d.example:7490",\#(token),"readOnly":true}"#)
        #expect(cache.status == 200 && object(cache)["readOnly"] as? Bool == true && kept.last?.readOnly == true, "\(cache.body)")
        for body in [#"{"auth":null}"#, #"{"mcp":true}"#, #"{"readOnly":"yes"}"#, #"{"readOnly":false,"paths":["/ac"]}"#,
                     #"{"paths":["ac"]}"#, #"{"paths":["/a/../b"]}"#, #"{"paths":["/a%2fb"]}"#, #"{"url":"http://127.0.0.1:7490"}"#] {
            #expect(await call("PUT", "/api/agent-proxy/entries/cache", body: body).status == 400, "\(body)")
        }
        // On this computer itself: with its paths said, by a name containers can have.
        let here = await call("PUT", "/api/agent-proxy/entries/cache", body: #"{"url":"http://127.0.0.1:7490","paths":["/ac","/cas"]}"#)
        #expect(here.status == 200 && object(here)["guestURL"] as? String == "http://cache.agent.internal:7490", "\(here.body)")
        #expect(object(cache)["guestURL"] == nil, "another computer's is reached by its own address")
        let said = parseJSON(here.body).flatMap(AgentProxyEntryInfo.init(json:))?.opens
        #expect(said == "Agents in the Sessions container may read /ac and /cas at http://127.0.0.1:7490, on this Mac itself, and can't write there. "
                + "This opens nothing else on this Mac. They reach it as http://cache.agent.internal:7490.", "\(said ?? "nothing")")
        #expect(await call("PUT", "/api/agent-proxy/entries/mcp", body: #"{"url":"http://127.0.0.1:7491/x",\#(token),"readOnly":true}"#).status == 400)
        #expect(await call("DELETE", "/api/agent-proxy/entries/cache").status == 200)
        // An MCP entry's host:port is its alone: no entry without auth (or with it) beside it, nor the other way.
        #expect(await call("PUT", "/api/agent-proxy/entries/tools", body: #"{"url":"http://mac-c.example:7481/mcp","mcp":true}"#).status == 200)
        let beside = await call("PUT", "/api/agent-proxy/entries/grants", body: #"{"url":"http://mac-c.example:7481/files"}"#)
        #expect(beside.status == 400 && beside.body.contains("tools"), "\(beside.body)")
        #expect(await call("PUT", "/api/agent-proxy/entries/grants", body: #"{"url":"http://mac-c.example:7480/files"}"#).status == 200, "another port")
        #expect(await call("PUT", "/api/agent-proxy/entries/tools", body: #"{"url":"http://mac-c.example:7480/mcp"}"#).status == 400, "nor an MCP entry moved onto it")
        let toolsGone = await call("DELETE", "/api/agent-proxy/entries/tools")
        let grantsGone = await call("DELETE", "/api/agent-proxy/entries/grants")
        #expect(toolsGone.status == 200 && grantsGone.status == 200)
        let list = await call("GET", "/api/agent-proxy/entries")
        #expect(((object(list)["entries"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String } == ["studio"])
        #expect(await call("DELETE", "/api/agent-proxy/entries/studio").status == 200 && kept.isEmpty)
        #expect(await call("DELETE", "/api/agent-proxy/entries/studio").status == 404)
    }

    @Test func theCommandLineSaysTheCallAndNoToken() async throws {
        let set = try EntryCommand.parse(["entry-set", "studio", "--url=http://mac-b.example:7481/mcp", "--header", "API_KEY",
                                          "--token=entries/studio", "--session-header=CLIENT_ID", "--mcp", "--containers=sessions"]).get()
        #expect(set.method == "PUT" && set.path == "/api/agent-proxy/entries/studio")
        let body = try #require((try? JSONSerialization.jsonObject(with: Data(set.body.utf8))) as? [String: Any])
        #expect(body["url"] as? String == "http://mac-b.example:7481/mcp" && body["mcp"] as? Bool == true)
        #expect((body["auth"] as? [String: String]) == ["header": "API_KEY", "token": "entries/studio", "sessionHeader": "CLIENT_ID"])
        #expect(try EntryCommand.parse(["entry-set", "studio", "--url=http://x"]).get().body == #"{"url":"http://x"}"#, "only what's given")
        #expect(try EntryCommand.parse(["entry-set", "studio", "--container-host=studio.agent.internal:7480", "--withheld-tools=a,b"]).get().body
                == #"{"containerHost":"studio.agent.internal:7480","withheldTools":["a","b"]}"#)
        #expect(try EntryCommand.parse(["entry-set", "studio", "--no-container-host"]).get().body == #"{"containerHost":null}"#)
        #expect(try EntryCommand.parse(["entry-set", "cache", "--read-only"]).get().body == #"{"readOnly":true}"#)
        #expect(try EntryCommand.parse(["entry-set", "cache", "--read-only", "--paths=/ac,/cas", "--no-query"]).get().body
                == #"{"paths":["/ac","/cas"],"query":false,"readOnly":true}"#)
        #expect(try EntryCommand.parse(["entry-set", "cache", "--no-read-only"]).get().body == #"{"paths":[],"query":false,"readOnly":false}"#)
        for wrong in [["entry-set"], ["entry-set", "studio", "--header=K"], ["entry-set", "studio", "--no-auth", "--token=t"],
                      ["entry-set", "studio", "--port=1"], ["entries", "x"], ["entry-set", "Studio", "--url=http://x"]] {
            if case .success = EntryCommand.parse(wrong) { Issue.record("\(wrong) was taken") }
        }
        secrets.set("agent-proxy/entries/studio", "very-secret-key")
        var printed: [String] = []
        var said: [String] = []
        let status = await EntryCommand.main(["entry-set", "studio", "--url=http://mac-b.example:7481/mcp", "--header=API_KEY",
                                              "--token=entries/studio", "--mcp"],
                                             call: { method, path, body in
                                                 let answer = await self.call(method, path, body: body)
                                                 return (answer.status, answer.body)
                                             }, out: { printed.append($0) }, err: { said.append($0) })
        #expect(status == 0, "\(said)")
        #expect(printed == ["studio: http://mac-b.example:7481/mcp · API_KEY: <entries/studio: kept> · MCP · for sessions"], "a new one is the Sessions container's alone")
        #expect(!(printed + said).joined().contains("very-secret-key"))
    }
}
}

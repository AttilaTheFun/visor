// Visor's MCP server (MCPBridge), as a wrapped agent's driver serves it:
// its tools and their calls, `approve` and the ways it ends, and the
// passed-on tools.

import Foundation
import Synchronization
@testable import VisorAgent
@testable import VisorMCPBridge
import VisorProtocol
@testable import VisorServer
import Testing

/// What the bridge said to the agent, in order.
private final class Said: MCPOutput {
    private let lines = Mutex<[JSONValue]>([])

    func send(_ message: JSONValue) { lines.withLock { $0.append(message) } }

    var all: [JSONValue] { lines.withLock { $0 } }

    /// The first message that answers `id`, once it has come.
    func answer(_ id: Int, within seconds: Double = 5) async -> JSONValue? {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let found = all.first(where: { $0["id"] == .number(Double(id)) }) { return found }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }
}

/// A server that answers each mode as told, and remembers what it was asked.
private final class FakeServer: MCPServerLink {
    struct State {
        var calls: [[String: JSONValue]] = []
        var asks: [[String: JSONValue]] = []
        var replies: [String: MCPReply] = [:]
        /// The answer to `approve`; nil: wait until given up.
        var answer: MCPAnswer?
        /// How long each call takes to be answered (a server that is slow).
        var delay: Duration = .zero
    }

    let state = Mutex(State())

    func call(_ fields: [String: JSONValue]) async -> MCPReply {
        let (reply, delay) = state.withLock { state in
            state.calls.append(fields)
            return (state.replies[fields["mode"]?.string ?? ""] ?? MCPReply(ok: true, text: ""), state.delay)
        }
        if delay > .zero { try? await Task.sleep(for: delay) }
        return reply
    }

    /// How many times the passed-on tools were asked for.
    var looks: Int { state.withLock { $0.calls.filter { $0["mode"]?.string == "mcp_tools" }.count } }

    /// Until `count` more looks have begun (or 10 s).
    func waitForLooks(_ count: Int) async {
        let target = looks + count
        let deadline = Date().addingTimeInterval(10)
        while looks < target, Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func ask(_ request: [String: JSONValue], _ asking: MCPAsking) async -> MCPAnswer {
        let answer = state.withLock { state in
            state.asks.append(request)
            return state.answer
        }
        if let answer { return answer }
        while asking.reason == nil { try? await Task.sleep(for: .milliseconds(10)) }
        return MCPAnswer(allow: false, answers: nil, reason: asking.reason)
    }
}

extension ServerTests {
@Suite @MainActor final class MCPBridgeTests {
    init() { TestPlatform.install() }

    private func bridge(approvals: Bool = false, contained: Bool = false, passesOn: Bool = true, server: FakeServer = FakeServer(),
                        timing: MCPTiming = MCPTiming()) -> (MCPBridge, FakeServer, Said) {
        let said = Said()
        return (MCPBridge(link: server, output: said, approvals: approvals, contained: contained, passesOn: passesOn, timing: timing),
                server, said)
    }

    private func call(_ id: Int, _ name: String, _ arguments: String = "{}", meta: String = "") -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)\#(meta)}}"#
    }

    private func text(_ answer: JSONValue?) -> String? { answer?["result"]["content"][0]["text"].string }

    private func names(_ answer: JSONValue?) -> [String]? { answer?["result"]["tools"].array?.compactMap { $0["name"].string } }

    /// How many times the agent was told the tools changed.
    private func changes(_ said: Said) -> Int { said.all.filter { $0["method"].string == "notifications/tools/list_changed" }.count }

    /// Until the agent has been told the tools changed `count` times (or 5 s).
    private func waitForChanges(_ said: Said, _ count: Int) async {
        let deadline = Date().addingTimeInterval(5)
        while changes(said) < count, Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private static let own = ["list_sessions", "send_message", "read_messages", "message_status", "read_inbox", "read_outbox", "take_file", "notify", "wake_me", "wake_ups", "release_admin", "move_into_admin", "move_out_of_admin", "restart_agent"]

    /// Passed-on tools as an endpoint gives them: schemas with many keys,
    /// which a parse puts in no set order.
    private static func passedOn(_ names: [String]) -> String {
        let properties = (0..<16).map { #""field\#($0)":{"type":"string","description":"Field \#($0)."}"# }.joined(separator: ",")
        let tools = names.map { name in
            #"{"name":"\#(name)","description":"\#(name), passed on.","inputSchema":{"type":"object","properties":{\#(properties)},"required":["field0","field1"]}}"#
        }
        return "[" + tools.joined(separator: ",") + "]"
    }

    @Test func testInitializeSaysWhereTheAgentRuns() async {
        let (here, _, said) = self.bridge()
        await here.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        let answer = await said.answer(1)
        #expect((answer?["result"]["protocolVersion"].string) == "2025-06-18")
        #expect((answer?["result"]["capabilities"]["tools"]["listChanged"].bool) == true)
        #expect((answer?["result"]["serverInfo"]["name"].string) == "visor")
        #expect(!(answer?["result"]["instructions"].string?.contains("Linux container") ?? true))

        let (inside, _, insideSaid) = self.bridge(contained: true)
        await inside.handle(#"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{}}"#)
        let contained = await insideSaid.answer(2)
        #expect((contained?["result"]["protocolVersion"].string) == "2024-11-05", "the protocol's own when the agent says none")
        #expect(contained?["result"]["instructions"].string?.contains("You run in a Linux container") ?? false)
        #expect(!(answer?["result"]["instructions"].string?.contains("aren't passed on") ?? true))

        // A runner's container agent, with none of the passed-on servers:
        // told its own tools are still here (pilot 4, 18 Nov).
        let (runner, _, runnerSaid) = self.bridge(passesOn: false)
        await runner.handle(#"{"jsonrpc":"2.0","id":3,"method":"initialize","params":{}}"#)
        let told = await runnerSaid.answer(3)?["result"]["instructions"].string ?? ""
        #expect(told.contains("send_message") && told.contains("aren't passed on"))
    }

    @Test func testTheToolsListedWithTheirOwnAndThePassedOn() async {
        let server = FakeServer()
        server.state.withLock { $0.replies["mcp_tools"] = MCPReply(ok: true, text: #"[{"name":"github__search","description":"Search"}]"#) }
        let (bridge, _, said) = self.bridge(approvals: true, server: server)
        await bridge.handle(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#)
        let names = await said.answer(3)?["result"]["tools"].array?.compactMap { $0["name"].string }
        #expect(names == ["approve", "list_sessions", "send_message", "read_messages", "message_status", "read_inbox", "read_outbox", "take_file", "notify", "wake_me", "wake_ups", "release_admin", "move_into_admin", "move_out_of_admin", "restart_agent",
                               "github__search"])

        let (plain, _, plainSaid) = self.bridge()
        await plain.handle(#"{"jsonrpc":"2.0","id":4,"method":"tools/list"}"#)
        let plainNames = await plainSaid.answer(4)?["result"]["tools"].array?.compactMap { $0["name"].string }
        #expect(plainNames == ["list_sessions", "send_message", "read_messages", "message_status", "read_inbox", "read_outbox", "take_file", "notify", "wake_me", "wake_ups", "release_admin", "move_into_admin", "move_out_of_admin", "restart_agent"], "no approve unless asked for")
    }

    /// mac_app is listed only where the owner named apps for this agent.
    @Test func testMacAppIsListedOnlyWithAppsNamed() async {
        for (named, last) in [([], "restart_agent"),
                              ([AdminAppName("halo", reopen: .always), AdminAppName("atlas"), AdminAppName("orbit", reopen: .ifNotRunning)], "mac_app")] {
            let server = FakeServer(), said = Said()
            let bridge = MCPBridge(link: server, output: said, approvals: false, contained: false, passesOn: false, apps: { named })
            await bridge.handle(#"{"jsonrpc":"2.0","id":50,"method":"tools/list"}"#)
            let tools = await said.answer(50)?["result"]["tools"].array ?? []
            #expect(tools.last?["name"].string == last && tools.count == Self.own.count + (named.isEmpty ? 0 : 1))
            guard !named.isEmpty else { continue }
            #expect(tools.last?["inputSchema"]["properties"]["app"]["enum"].array?.compactMap(\.string) == named.map(\.name))
            let words = tools.last?["description"].string ?? ""
            #expect(words.contains("allows it for: halo.") && words.contains("never asked to quit: orbit."), "\(words)")
            await bridge.handle(call(51, "mac_app", #"{"app":"halo","action":"show","path":"/bin/sh"}"#))
            _ = await said.answer(51)
            let asked = server.state.withLock { $0.calls.last }
            #expect(asked?["mode"] == .string("macApp") && asked?["app"] == .string("halo") && asked?["action"] == .string("show"))
            #expect(asked?["path"] == nil, "nothing else goes on")
        }
    }

    /// manage_session, and restart_agent's `all_idle`, are listed only for
    /// an agent that may administer Visor; no argument of its own making goes on.
    @Test func testTheAdminToolsAreListedOnlyForAnAdministrator() async {
        for on in [false, true] {
            let server = FakeServer(), said = Said()
            let bridge = MCPBridge(link: server, output: said, approvals: false, contained: false, passesOn: false, administers: { on })
            await bridge.handle(#"{"jsonrpc":"2.0","id":70,"method":"tools/list"}"#)
            let tools = await said.answer(70)?["result"]["tools"].array ?? []
            #expect(tools.compactMap { $0["name"].string } == Self.own + (on ? ["manage_session", "tool_servers", "visor_settings", "visor_logs"] : []))
            let restart = tools.first { $0["name"].string == "restart_agent" }
            #expect((restart?["inputSchema"]["properties"]["all_idle"].object != nil) == on)
            guard on else { continue }
            await bridge.handle(call(71, "manage_session", #"{"session":"s2","name":"New","archived":true,"drop_wake_ups":true,"mayAdminister":true,"skipPermissions":true}"#))
            _ = await said.answer(71)
            var asked = server.state.withLock { $0.calls.last }
            #expect(asked?["mode"] == .string("manageSession") && asked?["session"] == .string("s2") && asked?["name"] == .string("New"))
            #expect(asked?["archived"] == .bool(true) && asked?["dropWakeUps"] == .bool(true))
            #expect(asked?["mayAdminister"] == nil && asked?["skipPermissions"] == nil)
            await bridge.handle(call(72, "restart_agent", #"{"all_idle":true}"#))
            _ = await said.answer(72)
            asked = server.state.withLock { $0.calls.last }
            #expect(asked?["mode"] == .string("restartAgent") && asked?["allIdle"] == .bool(true))
            await bridge.handle(call(73, "tool_servers", #"{"action":"add","name":"x","url":"https://x.example/mcp","auth":{"token":"entries/y"},"headers":{}}"#))
            _ = await said.answer(73)
            asked = server.state.withLock { $0.calls.last }
            #expect(asked?["mode"] == .string("toolServers") && asked?["url"] == .string("https://x.example/mcp"))
            #expect(asked?["auth"] == nil && asked?["headers"] == nil)
            await bridge.handle(call(74, "visor_settings", #"{"action":"set","clients_keep_messages":false,"password":"x"}"#))
            _ = await said.answer(74)
            asked = server.state.withLock { $0.calls.last }
            await bridge.handle(call(75, "visor_logs", #"{"log":"server","since":"2026-12-31T08:00:00Z","lines":5,"path":"/etc/x"}"#))
            _ = await said.answer(75)
            let logs = server.state.withLock { $0.calls.last }
            #expect(logs?["mode"] == .string("visorLogs") && logs?["log"] == .string("server") && logs?["lines"] == .number(5) && logs?["path"] == nil)
            #expect(asked?["mode"] == .string("visorSettings") && asked?["clientsKeepMessages"] == .bool(false) && asked?["password"] == nil)
        }
    }

    /// make_box is listed only for an agent that may make one, and asks for a name alone.
    @Test func testMakeBoxIsListedOnlyWhereBoxesAreOn() async {
        for shown in [nil, ["/usr", "/etc"]] {
            let server = FakeServer(), said = Said()
            let bridge = MCPBridge(link: server, output: said, approvals: false, contained: false, passesOn: false, boxes: { shown })
            await bridge.handle(#"{"jsonrpc":"2.0","id":60,"method":"tools/list"}"#)
            let tools = await said.answer(60)?["result"]["tools"].array ?? []
            #expect(tools.count == Self.own.count + (shown == nil ? 0 : 1))
            guard shown != nil else { continue }
            #expect(tools.last?["name"].string == "make_box" && tools.last?["description"].string?.contains("/usr, /etc") == true)
            await bridge.handle(call(61, "make_box", #"{"name":"apps","rights":"all"}"#))
            _ = await said.answer(61)
            let asked = server.state.withLock { $0.calls.last }
            #expect(asked?["mode"] == .string("makeBox") && asked?["name"] == .string("apps") && asked?["rights"] == nil)
        }
    }

    /// An agent on a runner (VisorDriver's DrivenMCP): Visor's own tools
    /// only. The computer's passed-on ones aren't asked for, listed, looked
    /// at again or called, whatever the server would say.
    @Test func testAnAgentOnARunnerGetsOnlyVisorsOwnTools() async {
        let server = FakeServer()
        server.state.withLock { $0.replies["mcp_tools"] = MCPReply(ok: true, text: #"[{"name":"gh__pr_create","description":"Opens a pull request."}]"#) }
        let timing = MCPTiming(heartbeat: .seconds(20), unanswered: .seconds(60), watch: .milliseconds(30))
        let (bridge, _, said) = self.bridge(passesOn: false, server: server, timing: timing)
        await bridge.handle(#"{"jsonrpc":"2.0","id":30,"method":"tools/list"}"#)
        let names = await said.answer(30)?["result"]["tools"].array?.compactMap { $0["name"].string }
        #expect(names == ["list_sessions", "send_message", "read_messages", "message_status", "read_inbox", "read_outbox", "take_file", "notify", "wake_me", "wake_ups", "release_admin", "move_into_admin", "move_out_of_admin", "restart_agent"])

        await bridge.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        await bridge.handle(call(31, "gh__pr_create", #"{"title":"Sub-sessions"}"#))
        let refused = await said.answer(31)
        #expect((refused?["result"]["isError"].bool) == true)
        #expect(text(refused)?.contains("isn't one of Visor's tools") ?? false, Comment(rawValue: text(refused) ?? ""))
        try? await Task.sleep(for: .milliseconds(150))
        let modes = server.state.withLock { $0.calls.compactMap { $0["mode"]?.string } }
        #expect(!modes.contains("mcp_tools") && !modes.contains("mcp_call"), "never asked of the server: \(modes)")
        #expect(!(said.all.contains { $0["method"].string == "notifications/tools/list_changed" }), "nothing watched")
        await bridge.close()
    }

    @Test func testASessionToolGoesToTheServerUnderTheNamesAnAgentReachesFor() async {
        let server = FakeServer()
        server.state.withLock { $0.replies["send"] = MCPReply(ok: true, text: "Sent.") }
        let (bridge, _, said) = self.bridge(server: server)
        await bridge.handle(call(5, "send_message", #"{"session_id":"B","server_id":"S1","message":"Is the API done?"}"#))
        let answer = await said.answer(5)
        #expect(text(answer) == "Sent.")
        #expect((answer?["result"]["isError"].bool) == false)
        let fields = server.state.withLock { $0.calls.last }
        #expect((fields?["mode"]) == .string("send"))
        #expect((fields?["session"]) == .string("B"))
        #expect((fields?["server"]) == .string("S1"))
        #expect((fields?["text"]) == .string("Is the API done?"))

        await bridge.handle(call(6, "read_messages", #"{"session":"B","server":"S1","count":"7.5"}"#))
        _ = await said.answer(6)
        #expect((server.state.withLock { $0.calls.last?["rows"] }) == .number(8), "a count rounded as JavaScript's Math.round")
    }

    /// `notify`: its words to the server as `text`, and the server's
    /// answer back as it was.
    @Test func testNotifyGoesToTheServerWithItsWords() async {
        let server = FakeServer()
        server.state.withLock { $0.replies["notify"] = MCPReply(ok: true, text: "Sent to the person's devices.") }
        let (bridge, _, said) = self.bridge(server: server)
        await bridge.handle(call(9, "notify", #"{"text":"Hourly: 3 PRs merged."}"#))
        let answer = await said.answer(9)
        #expect(text(answer) == "Sent to the person's devices.")
        let fields = server.state.withLock { $0.calls.last }
        #expect((fields?["mode"]) == .string("notify"))
        #expect((fields?["text"]) == .string("Hourly: 3 PRs merged."))
        await bridge.close()
    }

    @Test func testASessionLeftOutIsSaidPlainly() async {
        let (bridge, server, said) = self.bridge()
        await bridge.handle(call(7, "send_message", #"{"text":"hi"}"#))
        let answer = await said.answer(7)
        #expect((answer?["result"]["isError"].bool) == true)
        #expect(text(answer)?.hasPrefix("send_message needs `session` and `server`") ?? false)
        #expect(server.state.withLock { $0.calls.isEmpty }, "nothing asked of the server")

        await bridge.handle(call(8, "make_coffee"))
        let unknown = await said.answer(8)
        #expect(text(unknown) == "No tool make_coffee")
        #expect((unknown?["result"]["isError"].bool) == true)
    }

    @Test func testAPassedOnToolIsPassedOnAndItsResultComesBackAsItWas() async {
        let server = FakeServer()
        server.state.withLock { $0.replies["mcp_call"] = MCPReply(ok: true, text: #"{"content":[{"type":"text","text":"3 results"}],"structured":{"n":3}}"#) }
        let (bridge, _, said) = self.bridge(server: server)
        await bridge.handle(call(9, "github__search", #"{"q":"visor"}"#))
        let answer = await said.answer(9)
        #expect(text(answer) == "3 results")
        #expect((answer?["result"]["structured"]["n"]) == .number(3))
        let asked = server.state.withLock { $0.calls.last }
        #expect((asked?["mode"]) == .string("mcp_call"))
        let request = parseJSON(asked?["text"]?.string ?? "")
        #expect((request?["tool"]) == .string("github__search"))
        #expect((request?["arguments"]["q"]) == .string("visor"))

        server.state.withLock { $0.replies["mcp_call"] = MCPReply(ok: false, text: "The endpoint is down.") }
        await bridge.handle(call(10, "github__search"))
        let failed = await said.answer(10)
        #expect((failed?["result"]["isError"].bool) == true)
        #expect(text(failed) == "The endpoint is down.")
    }

    @Test func testApproveAllowedTakesAQuestionsAnswersIntoTheToolsInput() async {
        let server = FakeServer()
        server.state.withLock { $0.answer = MCPAnswer(allow: true, answers: .object(["Which?": .string("Blue")]), reason: nil) }
        let (bridge, _, said) = self.bridge(approvals: true, server: server)
        await bridge.handle(call(11, "approve", #"{"tool_name":"AskUserQuestion","input":{"questions":[{"question":"Which?"}]}}"#))
        let decision = parseJSON(text(await said.answer(11)) ?? "")
        #expect((decision?["behavior"]) == .string("allow"))
        #expect((decision?["updatedInput"]["answers"]["Which?"]) == .string("Blue"))
        #expect((decision?["updatedInput"]["questions"][0]["question"]) == .string("Which?"))
        let asked = server.state.withLock { $0.asks.last }
        #expect((asked?["text"]) == .string("AskUserQuestion"))
        #expect((asked?["prompt"]) == .string("Which?"))
        #expect((asked?["questions"]?[0]["question"]) == .string("Which?"))
    }

    @Test func testApproveDeniedSaysWhy() async {
        let server = FakeServer()
        server.state.withLock { $0.answer = .no }
        let (bridge, _, said) = self.bridge(approvals: true, server: server)
        await bridge.handle(call(12, "approve", #"{"tool_name":"Bash","input":{"command":"rm -rf build\necho done"}}"#))
        let decision = parseJSON(text(await said.answer(12)) ?? "")
        #expect((decision?["behavior"]) == .string("deny"))
        #expect((decision?["message"]) == .string("The user denied this from Visor."))
        #expect((server.state.withLock { $0.asks.last?["prompt"] }) == .string("rm -rf build"), "the command's first line")
    }

    @Test func testApproveWithNoProgressIsAnsweredNotYetBeforeTheAgentGivesUp() async {
        let timing = MCPTiming(heartbeat: .seconds(20), unanswered: .milliseconds(100), watch: .seconds(30))
        let (bridge, _, said) = self.bridge(approvals: true, timing: timing)
        await bridge.handle(call(13, "approve", #"{"tool_name":"Bash","input":{"command":"make"}}"#))
        let decision = parseJSON(text(await said.answer(13)) ?? "")
        #expect((decision?["behavior"]) == .string("deny"))
        #expect(decision?["message"].string?.hasPrefix("The person has not answered in Visor for 25 minutes") ?? false)
    }

    @Test func testApproveSaysItIsStillWaitingAndIsLetGoOfWhenTheAgentGivesUp() async {
        let timing = MCPTiming(heartbeat: .milliseconds(30), unanswered: .seconds(60), watch: .seconds(30))
        let (bridge, server, said) = self.bridge(approvals: true, timing: timing)
        await bridge.handle(call(14, "approve", #"{"tool_name":"Bash","input":{"command":"make"}}"#, meta: #","_meta":{"progressToken":"p14"}"#))
        let deadline = Date().addingTimeInterval(5)
        while said.all.filter({ $0["method"].string == "notifications/progress" }).count < 2, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let beats = said.all.filter { $0["method"].string == "notifications/progress" }
        #expect(beats.count >= 2)
        #expect((beats.first?["params"]["progressToken"]) == .string("p14"))
        #expect((beats.first?["params"]["progress"]) == .number(1))

        await bridge.handle(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":14}}"#)
        try? await Task.sleep(for: .milliseconds(200))
        let late = await said.answer(14, within: 0.2)
        #expect(late == nil, "nothing answered for a call the agent gave up on")
        #expect((server.state.withLock { $0.asks.count }) == 1)
        let quiet = said.all.count
        try? await Task.sleep(for: .milliseconds(120))
        #expect(said.all.count == quiet, "no more progress once it's let go of")
    }

    @Test func testThePassedOnToolsAreLookedAtAgainAndTheAgentToldWhenTheyChange() async {
        let server = FakeServer()
        server.state.withLock { $0.replies["mcp_tools"] = MCPReply(ok: true, text: #"[{"name":"a__one"}]"#) }
        let timing = MCPTiming(heartbeat: .seconds(20), unanswered: .seconds(60), watch: .milliseconds(30))
        let (bridge, _, said) = self.bridge(server: server, timing: timing)
        await bridge.handle(#"{"jsonrpc":"2.0","id":15,"method":"tools/list"}"#)
        _ = await said.answer(15)
        await bridge.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(!(said.all.contains { $0["method"].string == "notifications/tools/list_changed" }), "nothing changed")

        server.state.withLock { $0.replies["mcp_tools"] = MCPReply(ok: true, text: #"[{"name":"a__one"},{"name":"a__two"}]"#) }
        let deadline = Date().addingTimeInterval(5)
        while !said.all.contains(where: { $0["method"].string == "notifications/tools/list_changed" }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect((said.all.filter { $0["method"].string == "notifications/tools/list_changed" }.count) == 1)
    }

    /// No word to the agent in many looks when nothing changed: the tools
    /// are held against what it was given as values, an object's keys in
    /// any order (0.64 compared their JSON as text, and since a parse puts
    /// a schema's keys in no set order it told the agent on every look,
    /// every 30 s, for days).
    @Test func testNoListChangedInManyLooksWhileNothingChanges() async {
        let server = FakeServer()
        server.state.withLock { $0.replies["mcp_tools"] = MCPReply(ok: true, text: Self.passedOn(["gh__pr_create", "oss__lease", "shireworks__exec"])) }
        let timing = MCPTiming(heartbeat: .seconds(20), unanswered: .seconds(60), watch: .milliseconds(10))
        let (bridge, _, said) = self.bridge(server: server, timing: timing)
        await bridge.handle(#"{"jsonrpc":"2.0","id":40,"method":"tools/list"}"#)
        #expect(names(await said.answer(40)) == Self.own + ["gh__pr_create", "oss__lease", "shireworks__exec"])
        await bridge.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        await server.waitForLooks(40)
        #expect(server.looks >= 41)
        #expect(changes(said) == 0, "nothing changed in \(server.looks - 1) looks")

        let one = parseJSON(#"{"name":"a","inputSchema":{"type":"object","required":["x"],"properties":{"x":{"type":"string"}}}}"#)!
        let other = parseJSON(#"{"inputSchema":{"properties":{"x":{"type":"string"}},"required":["x"],"type":"object"},"name":"a"}"#)!
        #expect(MCPBridge.signature([one]) == MCPBridge.signature([other]), "the same tool, its keys in another order")
        let changed = parseJSON(#"{"name":"a","inputSchema":{"type":"object","required":["y"]}}"#)!
        #expect(MCPBridge.signature([one]) != MCPBridge.signature([changed]))
        await bridge.close()
    }

    /// The server not answering (restarting) or slow: the list answers at
    /// once with Visor's own tools and the last good passed-on ones, and
    /// the agent isn't told anything changed; when the tools really change
    /// (an endpoint left out, then back), it is told once each time.
    @Test func testTheLastGoodToolsStayWhileTheServerDoesntAnswer() async {
        let server = FakeServer()
        let both = Self.passedOn(["gh__pr_create", "oss__lease"])
        server.state.withLock { $0.replies["mcp_tools"] = MCPReply(ok: true, text: both) }
        let timing = MCPTiming(heartbeat: .seconds(20), unanswered: .seconds(60), watch: .milliseconds(20), look: .milliseconds(200),
                               retry: .milliseconds(5))
        let (bridge, _, said) = self.bridge(server: server, timing: timing)
        await bridge.handle(#"{"jsonrpc":"2.0","id":50,"method":"tools/list"}"#)
        #expect(names(await said.answer(50)) == Self.own + ["gh__pr_create", "oss__lease"])
        await bridge.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)

        // Down: every look refused.
        server.state.withLock { $0.replies["mcp_tools"] = MCPReply(ok: false, text: "Visor is not reachable.") }
        await server.waitForLooks(10)
        await bridge.handle(#"{"jsonrpc":"2.0","id":51,"method":"tools/list"}"#)
        #expect(names(await said.answer(51, within: 0.1)) == Self.own + ["gh__pr_create", "oss__lease"], "at once, the last good list")

        // Slow: answering after the look's limit.
        server.state.withLock { state in
            state.replies["mcp_tools"] = MCPReply(ok: true, text: "[]")
            state.delay = .seconds(1)
        }
        await server.waitForLooks(3)
        await bridge.handle(#"{"jsonrpc":"2.0","id":52,"method":"tools/list"}"#)
        #expect(names(await said.answer(52, within: 0.1)) == Self.own + ["gh__pr_create", "oss__lease"], "a slow server's answer isn't waited on")

        // Back, as it was.
        server.state.withLock { state in
            state.replies["mcp_tools"] = MCPReply(ok: true, text: both)
            state.delay = .zero
        }
        try? await Task.sleep(for: .milliseconds(1100))
        await server.waitForLooks(5)
        #expect(changes(said) == 0, "down, slow and back as it was: nothing changed")

        // A real change: oss's tools left out (the server's, once it has
        // been gone long enough), and back.
        server.state.withLock { $0.replies["mcp_tools"] = MCPReply(ok: true, text: Self.passedOn(["gh__pr_create"])) }
        await waitForChanges(said, 1)
        await server.waitForLooks(5)
        #expect(changes(said) == 1)
        await bridge.handle(#"{"jsonrpc":"2.0","id":53,"method":"tools/list"}"#)
        #expect(names(await said.answer(53)) == Self.own + ["gh__pr_create"])
        server.state.withLock { $0.replies["mcp_tools"] = MCPReply(ok: true, text: both) }
        await waitForChanges(said, 2)
        await server.waitForLooks(5)
        #expect(changes(said) == 2)
        await bridge.close()
    }

    /// A first list the server doesn't answer: Visor's own tools, and the
    /// agent told once the passed-on ones come.
    @Test func testTheFirstListWithoutTheServerIsVisorsOwn() async {
        let server = FakeServer()
        server.state.withLock { $0.replies["mcp_tools"] = MCPReply(ok: false, text: "Visor is not reachable.") }
        let timing = MCPTiming(heartbeat: .seconds(20), unanswered: .seconds(60), watch: .milliseconds(20), look: .milliseconds(200),
                               retry: .milliseconds(5))
        let (bridge, _, said) = self.bridge(server: server, timing: timing)
        await bridge.handle(#"{"jsonrpc":"2.0","id":60,"method":"tools/list"}"#)
        #expect(names(await said.answer(60)) == Self.own)
        await bridge.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        await server.waitForLooks(3)
        #expect(changes(said) == 0)
        server.state.withLock { $0.replies["mcp_tools"] = MCPReply(ok: true, text: Self.passedOn(["gh__pr_create"])) }
        await waitForChanges(said, 1)
        await server.waitForLooks(5)
        #expect(changes(said) == 1)
        await bridge.handle(#"{"jsonrpc":"2.0","id":61,"method":"tools/list"}"#)
        #expect(names(await said.answer(61)) == Self.own + ["gh__pr_create"])
        await bridge.close()
    }

    /// A look the server answers in time is its answer, every time: the
    /// limit's timer, cancelled once the answer has come, gives nothing.
    /// (It gave nil, which now and then came first: a list without the
    /// passed-on tools the server had sent.)
    @Test func testAnAnswerInTimeIsNeverTakenForNone() async {
        var dropped = 0
        for _ in 0..<2000 {
            let answer = await MCPDeadline.first(within: .seconds(60)) { 1 }
            if answer == nil { dropped += 1 }
        }
        #expect(dropped == 0, "\(dropped) of 2000 answers in time taken for none")
    }

    @Test func testPingAndAnUnknownMethod() async {
        let (bridge, _, said) = self.bridge()
        await bridge.handle(#"{"jsonrpc":"2.0","id":16,"method":"ping"}"#)
        let pong = await said.answer(16)
        #expect((pong?["result"]) == .object([:]))
        await bridge.handle(#"{"jsonrpc":"2.0","id":17,"method":"resources/list"}"#)
        let unknown = await said.answer(17)
        #expect((unknown?["error"]["code"]) == .number(-32601))
        await bridge.handle(#"{"jsonrpc":"2.0","method":"notifications/whatever"}"#)
        await bridge.handle("not json")
        try? await Task.sleep(for: .milliseconds(50))
        #expect(said.all.count == 2, "a notification and a line that isn't JSON go unanswered")
    }
}
}

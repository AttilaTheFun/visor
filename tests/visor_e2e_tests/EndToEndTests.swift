// Visor end to end, with no model and no tokens: a real server (its socket
// file, its driver and dispatcher), its client as Visor.app is one (the
// live channel and REST at the socket file), the real agent-wrapper, and
// fake-claude (//tests/fake_claude) as every `claude`, playing a recorded
// turn (fixtures/): it thinks, says a few words, runs Bash, and replies.
//
// One session goes the whole way:
// 1. **Native:** started in a folder under "Application Support" (a space,
//    as on a Mac), its agent the server's own child. A message's turn goes
//    thinking, responding, waiting on its tool, idle, and its reply is a row.
// 2. **On a runner, container-style:** moved to a runner, which starts the
//    real agent-wrapper with a Claude folder of its own; the wrapper fetches
//    the conversation from the server's driver, resumes it, and dials the
//    driver. A message's turn goes through the same states, told by the
//    wrapper (agent_protocol 0.7.0's partial messages: visor#593), and its
//    reply carries the conversation on (turn 2 of it).
// 3. **Back:** moved back; the wrapper hands the conversation back, the
//    server puts it under Claude's folder for the native folder (with its
//    space: visor#592) and resumes it there. A message is answered as turn 3.
//
// And an upgrade: a server started on a data folder as 0.73 left it, its
// sessions in sessions.json and no server.sqlite, imports them, lists them,
// and resumes one with fake-claude where its conversation was.

import AgentProtocol
import ClaudeTranscript
import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

@Suite(.serialized) @MainActor final class EndToEndTests {
    private let root: URL
    private let port = Int(EndToEndTests.freePort())
    private var server: VisorServer!
    private var listening: VisorDriver.Listening!
    private var client: E2EClient!
    private var runner: E2ERunner?
    private let fakeLog: URL
    private let key = "visor-e2e-app-key"
    /// The server's data folder.
    private var store: URL { root.appendingPathComponent("store", isDirectory: true) }

    init() async throws {
        // Under /tmp, so that the folders' names are only the test's own:
        // the native one with a space, the runner's without.
        root = URL(fileURLWithPath: "/tmp/visor-e2e-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        fakeLog = root.appendingPathComponent("fake-claude.log")
        TestPlatform.install(dataDirectory: root.appendingPathComponent("data", isDirectory: true))

        // The server's Claude folder, and `claude` on its PATH: fake-claude,
        // playing the fixture.
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent("claude").path, withDestinationPath: try Self.runfile("FAKE_CLAUDE"))
        setenv("PATH", bin.path + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"), 1)
        setenv("CLAUDE_CONFIG_DIR", root.appendingPathComponent("native-claude").path, 1)
        setenv("FAKE_CLAUDE_RECORDING", try Self.runfile("RECORDING"), 1)
        setenv("FAKE_CLAUDE_LOG", fakeLog.path, 1)
        ClaudeSessionFiles.home = root.appendingPathComponent("home", isDirectory: true)
        // Agents as the server's own children: no hosts of their own
        // (a host is the program beside the server's binary).
        setenv("VISOR_DETACH_AGENT_HOST", "0", 1)

        VisorServer.storeRoot = store
        VisorServer.secrets = MemorySecrets()
    }

    /// The server started over the data folder as it stands, and its
    /// client logged in.
    private func start() async throws {
        let socket = root.appendingPathComponent("server.sock").path
        VisorServer.socketPathOverride = socket
        server = VisorServer(port: Self.freePort())
        server.sessionFolders = SessionFolders(sessions: root.appendingPathComponent("Application Support/Visor/Sessions").path)
        listening = VisorDriver.Listening(host: "127.0.0.1", port: port, url: "http://127.0.0.1:\(port)", harness: "claude")
        listening.serve(server)
        server.appKey = key
        server.password = "e2e"
        client = E2EClient(socket: socket, key: key)
        var connected = false
        for _ in 0..<100 where !connected {
            do {
                try await client.connect()
                connected = true
            } catch {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        #expect(connected, "the client logged in at the socket file")
    }

    isolated deinit {
        runner?.stop()
        client?.close()
        listening?.stop()
        server?.stop()
        VisorServer.socketPathOverride = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// A data dependency's path, from the variable its BUILD names it in
    /// (its runfiles location).
    private static func runfile(_ variable: String) throws -> String {
        let environment = ProcessInfo.processInfo.environment
        guard let location = environment[variable], let runfiles = environment["TEST_SRCDIR"] else {
            throw E2EFailure("\(variable) or TEST_SRCDIR isn't set: run this under bazel test")
        }
        return runfiles + "/" + location
    }

    private static func freePort() -> UInt16 { FreePort.loopback() }

    /// What the run said, for a failure's message: the fake's log and the
    /// wrapper's.
    private var said: String {
        let fake = (try? String(contentsOf: fakeLog, encoding: .utf8)) ?? ""
        return "fake-claude:\n\(fake)\nagent-wrapper:\n\(runner?.said ?? "")\nheard: \(client.heard.suffix(40))"
    }

    /// `value` once it is there, within `seconds`.
    private func eventually<T>(_ seconds: Double = 20, _ value: () -> T?) async -> T? {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            if let found = value() { return found }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return value()
    }

    /// Sends `text` to `session` and waits for its reply, as turn `turn` of
    /// its conversation: the turn states the client was told meanwhile.
    private func turn(_ session: String, says text: String, turn: Int) async throws -> [String] {
        let before = client.turns[session]?.count ?? 0
        client.send(.send(session: session, text: text))
        let reply = "Replied to turn \(turn): \(text)"
        let answered = await eventually { client.replies(session, containing: reply).first }
        let meaning = "turn \(turn) of the conversation, so the turns before it came along with every move, and Claude found them where it looks"
        try #require(answered != nil, "the reply \"\(reply)\" as a row: \(meaning)\n\(said)")
        let idle = await eventually { (client.turns[session] ?? []).dropFirst(before).last == "idle" ? true : nil }
        try #require(idle == true, "idle once the turn ended: \(Array((client.turns[session] ?? []).dropFirst(before)))\n\(said)")
        let seen = Array((client.turns[session] ?? []).dropFirst(before))
        print("visor-e2e: turn \(turn) (\"\(text)\"): \(seen)")
        return seen
    }

    /// Whether `seen` has thinking, then responding, then the tool waited
    /// on, then idle, in that order (with other states between).
    private func wentThroughItsStates(_ seen: [String]) -> Bool {
        let wanted: [(String) -> Bool] = [{ $0 == "thinking" }, { $0 == "responding" }, { $0.hasPrefix("waiting tool:Bash") }, { $0 == "idle" }]
        var next = 0
        for state in seen where next < wanted.count && wanted[next](state) { next += 1 }
        return next == wanted.count
    }

    @Test func aSessionGoesToARunnerAndBackWithItsTurnStatesAndReplies() async throws {
        try await start()
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "End to end", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        let native = record.info.cwd
        #expect(native.contains("Application Support"), "a folder with a space: \(native)")
        client.send(.subscribe(session: session))

        // 1. Native.
        let first = try await turn(session, says: "have a look", turn: 1)
        #expect(wentThroughItsStates(first), "natively: thinking, responding, the tool, idle: \(first)")
        #expect(!client.replies(session, containing: "Let me look at the folder.").isEmpty, "its words before the tool, as a row")
        let conversation = try #require(record.process.resumeID, "Claude's session, said in its init")

        // 2. On a runner, under the real agent-wrapper.
        let runnerRoot = root.appendingPathComponent("runner", isDirectory: true)
        var environment = ProcessInfo.processInfo.environment
        environment["CLAUDE_CONFIG_DIR"] = runnerRoot.appendingPathComponent("claude").path
        environment["HOME"] = runnerRoot.appendingPathComponent("home").path
        environment["AGENT_SESSIONS_DIR"] = runnerRoot.appendingPathComponent("sessions").path
        environment["AGENT_WRAPPER_CLAUDE"] = try Self.runfile("FAKE_CLAUDE")
        let runner = E2ERunner(port: port, wrapper: try Self.runfile("AGENT_WRAPPER"), environment: environment,
                               log: root.appendingPathComponent("agent-wrapper.log"))
        self.runner = runner
        var move = Envelope(type: "moveToRunner")
        move.session = session
        move.runsOn = "native"
        try await client.post("/sessions/\(session)/moveToRunner", move)
        let job = try await runner.claim()
        #expect(job.resumeSessionID == conversation, "the job carries the conversation on")
        try runner.start(job)
        let onRunner = await eventually { record.driven && record.info.cwd.hasPrefix(runnerRoot.path) ? record.info.cwd : nil }
        try #require(onRunner != nil, "the wrapper dialled the driver and the session works on the runner: \(record.info.cwd)\n\(said)")
        client.send(.subscribe(session: session))
        let second = try await turn(session, says: "on the runner", turn: 2)
        #expect(wentThroughItsStates(second), "under the wrapper: thinking, responding, the tool, idle: \(second)\n\(said)")

        // 3. Back, its conversation handed back into the native folder.
        var back = Envelope(type: "moveBack")
        back.cwd = native
        try await client.post("/sessions/\(session)/moveBack", back)
        let home = await eventually { !record.driven ? true : nil }
        try #require(home == true, "back on this computer\n\(said)")
        #expect(record.info.cwd == native)
        #expect(await runner.ended(within: 10), "the wrapper ended once it handed the session back")
        client.send(.subscribe(session: session))
        let third = try await turn(session, says: "back home", turn: 3)
        #expect(wentThroughItsStates(third), "natively again: \(third)")
        #expect(record.notice?.contains("with its turns on the runner") == true, "handed back: \(record.notice ?? "")")
    }

    /// A data folder of 0.73: sessions.json (a live session, an archived
    /// one, one under OpenRouter), no server.sqlite, and the live one's
    /// conversation in Claude's folder, one turn in. Started, the server
    /// imports them into server.sqlite, lists them as they were, and the
    /// live one resumes its conversation: a message is answered as turn 2.
    @Test func anUpgradeFromSessionsJSONListsAndResumesItsSessions() async throws {
        let live = UUID().uuidString.lowercased()
        let conversation = UUID().uuidString.lowercased()
        let cwd = root.appendingPathComponent("Application Support/Visor/Sessions/Upgraded", isDirectory: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        // Turn 1 in Claude's file, where fake-claude (and Claude) looks.
        // Its folder's name as Claude Code makes it (fake-claude's
        // ClaudeProjectFolder): every unit but an ASCII letter or digit "-".
        let folder = String(decoding: cwd.path.utf16.map { unit -> UInt16 in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: unit
            default: 0x2D
            }
        }, as: UTF16.self)
        let projects = root.appendingPathComponent("native-claude/projects/\(folder)", isDirectory: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let prompt: [String: Any] = ["type": "user", "uuid": "u-1", "parentUuid": NSNull(), "sessionId": conversation, "cwd": cwd.path,
                                     "message": ["role": "user", "content": "Before the upgrade"]]
        let reply: [String: Any] = ["type": "assistant", "uuid": "a-1", "parentUuid": "u-1", "sessionId": conversation, "cwd": cwd.path,
                                    "message": ["role": "assistant", "content": [["type": "text", "text": "Replied to turn 1: Before the upgrade"]]]]
        let lines = try [prompt, reply].map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        try (lines.joined(separator: "\n") + "\n").write(to: projects.appendingPathComponent(conversation + ".jsonl"), atomically: true, encoding: .utf8)
        let sessionsJSON = """
            [{"info":{"id":"archived-one","agent":"codex","cwd":"/tmp","title":"Put away","archived":true,"created":1764000000,
                      "agentState":"stopped"},"entries":[],"resumeID":"conv-x","shape":2},
             {"info":{"id":"\(live)","agent":"claude","cwd":"\(cwd.path)","title":"From 0.73","created":1764000100,"skipPermissions":true,
                      "contextLimit":200000,"contextCompacted":120000,"agentState":"running","placement":"host"},
              "entries":[{"id":"u-1","role":"user","text":"Before the upgrade","activities":[]},
                         {"id":"a-1","role":"assistant","text":"Replied to turn 1: Before the upgrade","activities":[]}],
              "resumeID":"\(conversation)","shape":2},
             {"info":{"id":"by-openrouter","agent":"openrouter","cwd":"/tmp","title":"Gone agent","created":1764000200},"entries":[]}]
            """
        try sessionsJSON.write(to: store.appendingPathComponent("sessions.json"), atomically: true, encoding: .utf8)
        #expect(!FileManager.default.fileExists(atPath: store.appendingPathComponent("server.sqlite").path))

        try await start()
        let listed = await eventually { client.listed.count == 3 ? client.listed : nil }
        try #require(listed != nil, "the client was listed the three sessions: \(client.listed.map(\.id))\n\(said)")
        #expect(client.listed.map(\.id) == ["archived-one", live, "by-openrouter"])
        let upgraded = try #require(client.listed.first { $0.id == live })
        #expect(upgraded.title == "From 0.73")
        #expect(upgraded.contextCompacted == 120000)
        #expect(client.listed.first { $0.id == "archived-one" }?.archived == true)
        #expect(client.listed.first { $0.id == "by-openrouter" }?.agent == .unavailable)
        #expect(FileManager.default.fileExists(atPath: store.appendingPathComponent("server.sqlite").path), "imported into server.sqlite")
        let mode = (try FileManager.default.attributesOfItem(atPath: store.appendingPathComponent("sessions.json").path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o444, "sessions.json kept, read-only, for a downgrade")

        client.send(.subscribe(session: live))
        let seen = try await turn(live, says: "after the upgrade", turn: 2)
        #expect(wentThroughItsStates(seen), "resumed: thinking, responding, the tool, idle: \(seen)")
        #expect(server.session(live)?.process.resumeID == conversation, "the same conversation, resumed")
    }
}

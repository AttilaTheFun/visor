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
// Then a native session both ways (ServerSettings.nativeAgentsDialIn): on
// the host path, then under the real agent-wrapper dialling the driver
// (the session driven, still this computer's), through a restart of the
// server that its wrapper survives and is taken back from, Stop Agent, and
// on the host path again. A session's effort as Claude's `--effort` on
// both paths, and a change of it restarting the agent with the new one.
// And a native Codex session under the wrapper,
// fake-codex (//tests/fake_codex) as its `codex`.
//
// And a turn's detail both ways: a native Claude session on the host path
// and another under the wrapper, fake-claude playing the same turn (it
// thinks, reads a picture, runs Bash and replies): their rows the same,
// the picture's included (agent_protocol 0.10.0's TranscriptEntry detail).
//
// And paging back in a driven session: a native session with a long
// conversation in Claude's file (60 turns) dials in under the wrapper,
// the server restarts, and the client pages back through the file to the
// first row, the file indexed for paging while its rows come from the
// wrapper.
//
// And an upgrade: a server started on a data folder as 0.73 left it, its
// sessions in sessions.json and no server.sqlite, imports them, lists them,
// and resumes one with fake-claude where its conversation was.
//
// Each test starts the server itself (`start()`), over the data folder as
// it stands: the upgrade test after writing its old one.

import AgentProtocol
import ClaudeTranscript
import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

@Suite(.serialized) @MainActor final class EndToEndTests {
    let root: URL
    let port = Int(EndToEndTests.freePort())
    var server: VisorServer!
    var listening: VisorDriver.Listening!
    var client: E2EClient!
    var runner: E2ERunner?
    let fakeLog: URL
    let key = "visor-e2e-app-key"
    /// The server's data folder.
    var store: URL { root.appendingPathComponent("store", isDirectory: true) }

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
        VisorServer.socketPathOverride = root.appendingPathComponent("server.sock").path
    }

    /// The server started over the data folder as it stands (a restart's,
    /// the second time), its driver on `port`, and its client logged in at
    /// the socket file.
    func start() async throws {
        let socket = root.appendingPathComponent("server.sock").path
        server = VisorServer(port: Self.freePort())
        server.sessionFolders = SessionFolders(sessions: root.appendingPathComponent("Application Support/Visor/Sessions").path)
        // Native wrappers dial its socket file, as the app's do.
        listening = VisorDriver.Listening(host: "127.0.0.1", port: port, url: "http://127.0.0.1:\(port)", harness: "claude",
                                          socket: root.appendingPathComponent("driver.sock").path)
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

    /// The server gone as a relaunch leaves it (its agents under hosts and
    /// wrappers left working), its driver's port closed with every stream
    /// on it, and another made in its place from the store. Its driver's
    /// port is let go only once the old listener has shut down (stop
    /// cancels it), so the new one waits for it rather than fail to bind.
    func restartServer() async throws {
        await server.leaveAgents()
        client.close()
        listening.stop()
        server.stop()
        // The old driver's port and socket file let go before the new one
        // takes them: nothing of its still closing under the new one.
        let ended = await listening.stopped()
        print("visor-e2e: the old driver \(ended ? "ended" : "was still closing after 10 s")")
        let free = await eventually(10) { FreePort.isFree(UInt16(port)) ? true : nil }
        try #require(free == true, "the old driver let go of its port \(port)")
        try await start()
    }

    isolated deinit {
        runner?.stop()
        // A native session's wrapper the test left running.
        for placed in server?.nativeWrappers.agents.values.map({ $0 }) ?? [] where placed.pid > 0 { kill(placed.pid, SIGKILL) }
        client?.close()
        listening?.stop()
        server?.stop()
        VisorServer.socketPathOverride = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// A data dependency's path, from the variable its BUILD names it in
    /// (its runfiles location).
    static func runfile(_ variable: String) throws -> String {
        let environment = ProcessInfo.processInfo.environment
        guard let location = environment[variable], let runfiles = environment["TEST_SRCDIR"] else {
            throw E2EFailure("\(variable) or TEST_SRCDIR isn't set: run this under bazel test")
        }
        return runfiles + "/" + location
    }

    static func freePort() -> UInt16 { FreePort.loopback() }

    /// What the run said, for a failure's message: the fake's log and the
    /// wrappers' (a runner's, and the native sessions').
    var said: String {
        let fake = (try? String(contentsOf: fakeLog, encoding: .utf8)) ?? ""
        let folder = store.appendingPathComponent("wrappers", isDirectory: true)
        let native = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted().map { name in
            "\(name):\n" + ((try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "")
        }.joined(separator: "\n")
        let server = TestPlatform.lines.withLock { $0.suffix(60) }.joined(separator: "\n")
        return "fake-claude:\n\(fake)\nagent-wrapper:\n\(runner?.said ?? "")\nnative agent-wrappers:\n\(native)\nserver:\n\(server)\n"
            + "heard: \(client.heard.suffix(40))"
    }

    /// `value` once it is there, within `seconds`.
    func eventually<T>(_ seconds: Double = 20, _ value: () -> T?) async -> T? {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            if let found = value() { return found }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return value()
    }

    /// Sends `text` to `session` and waits for its reply, as turn `turn` of
    /// its conversation: the turn states the client was told meanwhile.
    func turn(_ session: String, says text: String, turn: Int) async throws -> [String] {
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
    func wentThroughItsStates(_ seen: [String]) -> Bool {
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

    /// The session's wrapper under this server, once its stream is live:
    /// its agent's id and process id.
    func dialledIn(_ session: String, seconds: Double = 30) async -> (agent: String, pid: Int32)? {
        await eventually(seconds) { () -> (String, Int32)? in
            guard let record = server.session(session), server.isDialIn(record), record.info.agentState == .running,
                  (record.process as? DrivenProcess)?.isAttached == true, let move = record.move,
                  let placed = server.nativeWrappers.agents[move.agent], placed.pid > 0 else { return nil }
            return (move.agent, placed.pid)
        }
    }

    /// Whether `pid` has gone (reaped by the server's watch, or never ours).
    func gone(_ pid: Int32, within seconds: Double = 20) async -> Bool {
        await eventually(seconds) { kill(pid, 0) != 0 ? true : nil } == true
    }

    /// A native session both ways (ServerSettings.nativeAgentsDialIn):
    /// 1. setting off, its agent the server's own child (the host path);
    /// 2. setting on, the agent already running keeps that path;
    /// 3. Restart Agent starts it under the real agent-wrapper, which dials
    ///    the driver: its turn states and reply come over the wrapper's
    ///    stream, the session driven but this computer's;
    /// 4. the server restarts (as a relaunch leaves it): the same wrapper
    ///    survives, dials the new server's driver, and is taken back by its
    ///    agent's id; a turn carries on in it;
    /// 5. Stop Agent ends the wrapper;
    /// 6. setting off again, Start Agent carries the conversation on the
    ///    host path. One conversation throughout: each reply is the turn
    ///    after the last.
    @Test func aNativeSessionDialsInUnderTheWrapperAndSurvivesARestart() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        try await start()
        server.settings.nativeAgentsDialIn = false
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Dial in", skipPermissions: true))
        var record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))

        // 1. The host path.
        let first = try await turn(session, says: "on the host", turn: 1)
        #expect(wentThroughItsStates(first), "on the host path: \(first)")
        #expect(!record.driven && record.process.processID != nil, "the server's own child runs it")

        // 2. Set to dial in: the running agent keeps its path.
        server.settings.nativeAgentsDialIn = true
        _ = try await turn(session, says: "still on the host", turn: 2)
        #expect(!record.driven, "an agent running on the host path keeps it until its next start")

        // 3. Its next start is under agent-wrapper.
        server.restartAgent(record)
        let wrapper = try #require(await dialledIn(session), "the wrapper started and dialled the driver\n\(said)")
        // At the driver's socket file, not its port.
        let socket = root.appendingPathComponent("driver.sock").path
        #expect(server.nativeWrappers.driverURL == "unix://" + socket, "native wrappers given the socket file: \(server.nativeWrappers.driverURL ?? "none")")
        #expect(said.contains("driver \(socket)"), "the wrapper dialled the socket file\n\(said)")
        #expect(record.info.placement == .host, "a dial-in session is this computer's")
        // Its wrapper's version, as `agent-wrapper --version` says it, from
        // its hello (Session details shows it).
        let asked = Process()
        asked.executableURL = URL(fileURLWithPath: try Self.runfile("AGENT_WRAPPER"))
        asked.arguments = ["--version"]
        let out = Pipe()
        asked.standardOutput = out
        try asked.run()
        asked.waitUntilExit()
        let version = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(asked.terminationStatus == 0 && version.hasPrefix("agent-wrapper "), "\(version)")
        #expect(record.info.wrapperVersion.map { "agent-wrapper " + $0 } == version, "\(record.info.wrapperVersion ?? "none") vs \(version)")
        #expect(record.move?.wrapperPID == wrapper.pid, "its wrapper's pid kept with the session")
        let third = try await turn(session, says: "under the wrapper", turn: 3)
        #expect(wentThroughItsStates(third), "under the wrapper: thinking, responding, the tool, idle: \(third)\n\(said)")

        // 4. A restart of the server: the wrapper works on and dials back.
        try await restartServer()
        record = try #require(server.session(session), "the session read back")
        #expect(record.driven && server.isDialIn(record), "read back as dialling in")
        let back = try #require(await dialledIn(session), "the wrapper dialled the new server's driver\n\(said)")
        #expect(back.pid == wrapper.pid && back.agent == wrapper.agent, "the same wrapper, taken back by its agent's id: \(back) \(wrapper)")
        client.send(.subscribe(session: session))
        let fourth = try await turn(session, says: "after the restart", turn: 4)
        #expect(wentThroughItsStates(fourth), "re-attached: \(fourth)\n\(said)")

        // 5. Stop Agent ends the wrapper.
        server.stopAgent(record)
        #expect(await gone(wrapper.pid), "Stop Agent ended the wrapper")
        #expect(record.info.agentState == .stopped)

        // 6. Set otherwise again: Start Agent is on the host path.
        server.settings.nativeAgentsDialIn = false
        server.startAgent(record)
        let home = await eventually { !record.driven ? true : nil }
        try #require(home == true, "on the host path again\n\(said)")
        let fifth = try await turn(session, says: "home again", turn: 5)
        #expect(wentThroughItsStates(fifth), "on the host path again: \(fifth)")
        #expect(record.process.processID != nil, "the server's own child again")
    }

    /// The effort each fake-claude was started with (`--effort`, or
    /// "none"), in the order they started: its log's first line of each.
    private var claudeEfforts: [String] {
        let log = (try? String(contentsOf: fakeLog, encoding: .utf8)) ?? ""
        return log.split(separator: "\n").compactMap { line in line.range(of: ", effort ").map { String(line[$0.upperBound...]) } }
    }

    /// A session's effort reaches Claude as `--effort`, and a change of it
    /// restarts the agent with the new one, on both paths:
    /// 1. on the host path (ClaudeProcess), set before a turn: the turn's
    ///    claude starts with it;
    /// 2. under the real agent-wrapper (AGENT_JOB's `effort`, which its
    ///    Claude launch passes on: agent_protocol#23), from the session;
    /// 3. changed between turns, under the wrapper: a new wrapper, its
    ///    claude with the new effort, carrying the conversation on.
    @Test func aSessionsEffortReachesClaudeOnBothPathsAndAChangeRestartsIt() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        try await start()
        server.settings.nativeAgentsDialIn = false
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Effort", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))

        // 1. The host path.
        client.send(.settings(session: session, model: nil, effort: "high"))
        let set = await eventually { record.info.effort == "high" ? true : nil }
        try #require(set == true, "the session's effort set")
        _ = try await turn(session, says: "on the host", turn: 1)
        #expect(!record.driven)
        #expect(claudeEfforts.last == "high", "the host's claude started with --effort high: \(claudeEfforts)\n\(said)")

        // 2. Under the wrapper.
        server.settings.nativeAgentsDialIn = true
        server.restartAgent(record)
        let wrapper = try #require(await dialledIn(session), "the wrapper started and dialled the driver\n\(said)")
        _ = try await turn(session, says: "under the wrapper", turn: 2)
        #expect(record.move?.effort == "high", "AGENT_JOB's effort, from the session")
        #expect(claudeEfforts.last == "high", "the wrapper's claude started with --effort high: \(claudeEfforts)\n\(said)")

        // 3. Changed between turns: the agent restarted with it.
        let before = claudeEfforts.count
        client.send(.settings(session: session, model: nil, effort: "max"))
        let restarted = await eventually { record.move.map { $0.agent != wrapper.agent } == true ? true : nil }
        try #require(restarted == true, "a new wrapper's agent for the new effort\n\(said)")
        let next = try #require(await dialledIn(session), "the new wrapper dialled the driver\n\(said)")
        #expect(next.pid != wrapper.pid)
        _ = try await turn(session, says: "with more effort", turn: 3)
        #expect(record.move?.effort == "max")
        #expect(claudeEfforts.count > before && claudeEfforts.last == "max",
                "the new wrapper's claude started with --effort max: \(claudeEfforts)\n\(said)")
        #expect(await gone(wrapper.pid), "the wrapper before ended")
        server.stopAgent(record)
    }

    /// A native Codex session under the real agent-wrapper (its codex
    /// harness, agent_protocol#21), fake-codex as its `codex`: a message's
    /// reply comes over the wrapper's stream and its turn ends, the
    /// session carrying Codex's thread on; Stop Agent ends the wrapper.
    @Test func aNativeCodexSessionDialsInUnderTheWrapper() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        let codexLog = root.appendingPathComponent("fake-codex.log").path
        let script = root.appendingPathComponent("bin/codex")
        let body = "#!/bin/sh\nexec '\(try Self.runfile("FAKE_CODEX"))' \"$@\" '\(try Self.runfile("CODEX_RECORDING"))' '\(codexLog)'\n"
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try await start()
        server.settings.nativeAgentsDialIn = true
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .codex, cwd: "~", title: "Codex dials in", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))
        let codexSaid = { (try? String(contentsOfFile: codexLog, encoding: .utf8)) ?? "" }

        client.send(.send(session: session, text: "list the files"))
        let wrapper = try #require(await dialledIn(session), "the wrapper started and dialled the driver\n\(said)\nfake-codex:\n\(codexSaid())")
        let reply = await eventually { client.replies(session, containing: "Two files, from Codex.").first }
        try #require(reply != nil, "Codex's reply as a row\n\(said)\nfake-codex:\n\(codexSaid())")
        let idle = await eventually { client.turns[session]?.last == "idle" ? true : nil }
        #expect(idle == true, "idle once its turn ended: \(client.turns[session] ?? [])")
        print("visor-e2e: codex turn: \(client.turns[session] ?? [])")
        #expect(record.info.placement == .host && record.info.agent == .codex)
        #expect(record.move?.conversation == "01a22a57-ed69-7960-ab41-03c605280d5b", "Codex's thread, which its next agent resumes")

        server.stopAgent(record)
        #expect(await gone(wrapper.pid), "Stop Agent ended the wrapper")
    }

    /// Claude's folder's name for `cwd`, as Claude Code makes it
    /// (fake-claude's ClaudeProjectFolder): every unit but an ASCII letter
    /// or digit "-".
    private static func projectFolder(_ cwd: URL) -> String {
        String(decoding: cwd.path.utf16.map { unit -> UInt16 in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: unit
            default: 0x2D
            }
        }, as: UTF16.self)
    }

    /// A driven session pages back through its file after a restart: a
    /// session whose conversation is 60 turns long in Claude's file dials
    /// in under the wrapper and takes a turn; the server restarts (keeping
    /// the last rows it held, and the wrapper's since it started); the
    /// client is told there is more, and pages back to the conversation's
    /// first row, each row once. Before, a driven session had no file to
    /// page in, and the turns before its last rows were out of reach.
    @Test func aDrivenSessionPagesBackThroughItsFileAfterARestart() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        let live = UUID().uuidString.lowercased()
        let conversation = UUID().uuidString.lowercased()
        let cwd = root.appendingPathComponent("Application Support/Visor/Sessions/Long", isDirectory: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        let projects = root.appendingPathComponent("native-claude/projects/\(Self.projectFolder(cwd))", isDirectory: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        var lines: [String] = []
        var parent: Any = NSNull()
        for turn in 1...60 {
            let prompt: [String: Any] = ["type": "user", "uuid": "u-\(turn)", "parentUuid": parent, "sessionId": conversation, "cwd": cwd.path,
                                         "message": ["role": "user", "content": "Turn \(turn)"]]
            let reply: [String: Any] = ["type": "assistant", "uuid": "a-\(turn)", "parentUuid": "u-\(turn)", "sessionId": conversation, "cwd": cwd.path,
                                        "message": ["id": "msg-\(turn)", "role": "assistant",
                                                    "content": [["type": "text", "text": "Replied to turn \(turn): Turn \(turn)"]]]]
            lines += try [prompt, reply].map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
            parent = "a-\(turn)"
        }
        try (lines.joined(separator: "\n") + "\n").write(to: projects.appendingPathComponent(conversation + ".jsonl"), atomically: true, encoding: .utf8)
        let sessionsJSON = """
            [{"info":{"id":"\(live)","agent":"claude","cwd":"\(cwd.path)","title":"Long","created":1764000100,"skipPermissions":true,
                      "agentState":"running","placement":"host"},
              "entries":[],"resumeID":"\(conversation)","shape":2}]
            """
        try sessionsJSON.write(to: store.appendingPathComponent("sessions.json"), atomically: true, encoding: .utf8)

        try await start()
        server.settings.nativeAgentsDialIn = true
        client.send(.subscribe(session: live))
        _ = try await turn(live, says: "under the wrapper", turn: 61)
        let wrapper = try #require(await dialledIn(live), "the wrapper started and dialled the driver\n\(said)")

        try await restartServer()
        let record = try #require(server.session(live), "the session read back")
        #expect(record.driven, "read back as driven")
        let back = try #require(await dialledIn(live), "the wrapper dialled the new server's driver\n\(said)")
        #expect(back.pid == wrapper.pid)
        let told = await eventually { server.session(live)?.transcriptEnvelope.more == true ? true : nil }
        #expect(told == true, "the client is told there are rows before those held")

        var oldest = try #require(record.entries.first?.id, "rows held after the restart")
        let held = record.entries.count
        var paged: [TranscriptEntry] = []
        for _ in 0..<20 {
            let page = await record.earlier(before: oldest)
            let rows = page.entries ?? []
            paged = rows + paged
            guard page.more == true, let first = rows.first?.id else { break }
            oldest = first
        }
        let all = paged + record.entries
        print("visor-e2e: \(held) rows held after the restart, \(paged.count) paged back")
        #expect(all.first?.text == "Turn 1", "paged back to the conversation's first row: \(all.prefix(3).map(\.text))")
        #expect(all.contains { $0.text == "Replied to turn 30: Turn 30" })
        #expect(Set(all.map(\.id)).count == all.count, "each row once")
        #expect(all.filter { $0.text.hasPrefix("Replied to turn 61") }.count == 1, "the wrapper's turn once")

        server.stopAgent(record)
        #expect(await gone(wrapper.pid), "Stop Agent ended the wrapper")
    }

    /// The rows of `session`'s turn, once its reply has come and its
    /// picture is among them, user rows aside (theirs are by the message's
    /// id on one path and the file's line on the other), turn numbers as
    /// "N".
    private func detailRows(_ session: String, says text: String) async throws -> [TranscriptEntry] {
        client.send(.send(session: session, text: text))
        let rows = await eventually(30) { () -> [TranscriptEntry]? in
            guard let record = server.session(session), !record.info.busy,
                  record.entries.contains(where: { $0.text.contains("The picture is red.") }),
                  record.entries.contains(where: { !$0.images.isEmpty }) else { return nil }
            return record.entries.filter { $0.role != .user }
        }
        return try #require(rows, "the turn's rows, its picture's among them\n\(said)")
    }

    /// The same turn on the host path and under the wrapper: thinking,
    /// words, a Read whose result carries a picture, Bash, a reply. The
    /// rows are the same, ids too (Claude's message ids, and each result
    /// by its line's uuid), and the picture is one file, measured.
    @Test func aTurnsDetailIsTheSameOnTheHostPathAndUnderTheWrapper() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        setenv("FAKE_CLAUDE_RECORDING", try Self.runfile("PICTURE_RECORDING"), 1)
        defer {
            unsetenv("VISOR_AGENT_WRAPPER")
            setenv("FAKE_CLAUDE_RECORDING", (try? Self.runfile("RECORDING")) ?? "", 1)
        }
        try await start()

        server.settings.nativeAgentsDialIn = false
        let hosted = UUID().uuidString.lowercased()
        client.send(.start(id: hosted, agent: .claude, cwd: "~", title: "Detail on the host", skipPermissions: true))
        let hostRecord = try #require(await eventually { server.session(hosted) }, "the host session started")
        client.send(.subscribe(session: hosted))
        let host = try await detailRows(hosted, says: "show me")
        #expect(!hostRecord.driven, "the server's own child")

        server.settings.nativeAgentsDialIn = true
        let wrapped = UUID().uuidString.lowercased()
        client.send(.start(id: wrapped, agent: .claude, cwd: "~", title: "Detail under the wrapper", skipPermissions: true))
        _ = try #require(await eventually { server.session(wrapped) }, "the wrapped session started")
        client.send(.subscribe(session: wrapped))
        let driven = try await detailRows(wrapped, says: "show me")
        #expect(server.session(wrapped)?.driven == true, "driven: under the wrapper")
        print("visor-e2e: host rows \(host)\nvisor-e2e: wrapper rows \(driven)")

        #expect(driven == host, "the same rows both ways\n\(said)")
        #expect(host.map(\.id) == ["msg_p1_a", "tool-file-pu1-1", "msg_p1_b", "tool-file-pu2-1", "msg_p1_c"])
        #expect(host.first?.text == "Let me look at the picture.")
        #expect(host.first?.activities == ["Read: /shots/red.png"])
        let picture = try #require(host.first { !$0.images.isEmpty })
        #expect(picture.text == "A picture, 3 by 2.")
        #expect(picture.toolName == "tool_result")
        #expect(picture.images.count == 1 && picture.images.first?.hasSuffix("/red.png") == true, "kept under the file's name: \(picture.images)")
        #expect(picture.imageSizes == [ImageSize(width: 3, height: 2)], "measured: \(picture.imageSizes)")
        #expect(host.contains { $0.activities == ["Bash: ls | wc -l"] })

        if let record = server.session(wrapped) { server.stopAgent(record) }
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

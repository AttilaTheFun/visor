// A turn's live state end to end, as a client hears it (its `turn`
// envelopes, and the state each subscription begins with), on the host path
// and under the real agent-wrapper (a native session dialling in, which
// runs the wrapper as a container session's does):
//
// - a turn under the wrapper goes through the same states as on the host,
//   each lasting as long;
// - Agent Simulator's turns (fixtures/agent_simulator_turns.jsonl): a turn
//   Claude begins itself when a command it ran in the background ends, with
//   22 tool calls (Bash, Read, MCP tools), some ending in 15 ms: every tool
//   is told, each for at least the time a tool is held, the same on both
//   paths;
// - a server restarted while a tool runs: the client sees the tool still
//   running once the wrapper has dialled the new server, then idle.

import Foundation
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

extension EndToEndTests {
    /// How long a tool's state is shown at least (TurnPacer.toolHeld), and
    /// what a client's clock may take off it.
    static let toolHeld = 0.5
    static let heldSlack = 0.1
    /// How far a state's time under the wrapper may be from the host's.
    static let pathTolerance = 0.3

    /// The states `session`'s client heard from `mark` on, each with how
    /// long it lasted (the last, nil), a state heard again in a row once.
    func spans(_ session: String, from mark: Int) -> [(said: String, lasted: Double?)] {
        var heard: [(said: String, at: ContinuousClock.Instant)] = []
        for (at, said) in (client.timeline[session] ?? []).dropFirst(mark) where heard.last?.said != said { heard.append((said, at)) }
        return heard.enumerated().map { index, state in
            (state.said, index + 1 < heard.count ? Self.seconds(heard[index + 1].at - state.at) : nil)
        }
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// Whether `seen` (spans) matches `expected` state for state, each
    /// lasting as long within `pathTolerance`: the first (sending, which
    /// ends when each path's agent takes the message) and the last aside.
    func sameStates(_ seen: [(said: String, lasted: Double?)], as expected: [(said: String, lasted: Double?)]) -> Bool {
        guard seen.map(\.said) == expected.map(\.said) else { return false }
        for (index, (mine, theirs)) in zip(seen, expected).enumerated() where index > 0 {
            guard let mine = mine.lasted, let theirs = theirs.lasted else { continue }
            if abs(mine - theirs) > Self.pathTolerance { return false }
        }
        return true
    }

    /// The states in words with their times, for a failure's message.
    static func shown(_ spans: [(said: String, lasted: Double?)]) -> String {
        spans.map { "\($0.said) (\($0.lasted.map { String(format: "%.2f s", $0) } ?? "…"))" }.joined(separator: " → ")
    }

    /// The timeline's length now: where a turn's states begin.
    func mark(_ session: String) -> Int { client.timeline[session]?.count ?? 0 }

    /// Sends `text` to `session` and waits for the reply `reply` and the
    /// session idle after it: the states from the message on.
    func run(_ session: String, says text: String, until reply: String, seconds: Double = 60) async throws -> [(said: String, lasted: Double?)] {
        let start = mark(session)
        client.send(.send(session: session, text: text))
        let answered = await eventually(seconds) { client.replies(session, containing: reply).first }
        try #require(answered != nil, "the reply \"\(reply)\" as a row\n\(said)")
        let idle = await eventually(10) { client.timeline[session]?.last?.said == "idle" ? true : nil }
        try #require(idle == true, "idle once the turn ended: \(Self.shown(spans(session, from: start)))\n\(said)")
        // A moment for anything told after its end.
        try await Task.sleep(for: .milliseconds(300))
        // From the message on: not the idle a subscription told late.
        return Array(spans(session, from: start).drop { $0.said == "idle" })
    }

    /// The same turn on the host path and under the wrapper: the same
    /// states, each as long (within pathTolerance). The second turn of
    /// each, its agent already running.
    @Test func aTurnUnderTheWrapperGoesAsOnTheHost() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        try await start()
        server.settings.nativeAgentsDialIn = false
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Both paths", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))
        _ = try await run(session, says: "first", until: "Replied to turn 1: first")
        let host = try await run(session, says: "on the host", until: "Replied to turn 2: on the host")
        #expect(!record.driven)

        server.settings.nativeAgentsDialIn = true
        server.restartAgent(record)
        _ = try #require(await dialledIn(session), "the wrapper started and dialled the driver\n\(said)")
        _ = try await run(session, says: "third", until: "Replied to turn 3: third")
        let wrapped = try await run(session, says: "under the wrapper", until: "Replied to turn 4: under the wrapper")
        print("visor-e2e: host: \(Self.shown(host))\nvisor-e2e: wrapper: \(Self.shown(wrapped))")
        #expect(wentThroughItsStates(host.map(\.said)), "on the host: \(Self.shown(host))")
        #expect(sameStates(wrapped, as: host), "under the wrapper as on the host:\n host:    \(Self.shown(host))\n wrapper: \(Self.shown(wrapped))")
        server.stopAgent(record)
    }

    /// Which of the 22 tools of Agent Simulator's own turn `seen` never
    /// showed, and which showed for less than toolHeld (by its step).
    func toolsShown(_ seen: [(said: String, lasted: Double?)]) -> (missing: [Int], short: [String]) {
        var missing: [Int] = [], short: [String] = []
        for step in 1...22 {
            let mine = { (said: String) in said.hasPrefix("waiting tool:") && (said.contains("step-\(step).") || said.hasSuffix("step-\(step)")) }
            guard let first = seen.firstIndex(where: { mine($0.said) }) else {
                missing.append(step)
                continue
            }
            // Begun by its name alone (its block's start), then its label.
            let named = first > 0 && seen[first - 1].said.hasPrefix("waiting tool:") && !seen[first - 1].said.contains("step-")
            var lasted = named ? seen[first - 1].lasted ?? 0 : 0
            for state in seen[first...] {
                guard mine(state.said) else { break }
                lasted += state.lasted ?? .infinity
            }
            if lasted < Self.toolHeld - Self.heldSlack { short.append("step-\(step): \(String(format: "%.3f s", lasted))") }
        }
        return (missing, short)
    }

    /// Agent Simulator's turns: a message's turn starts a build in the
    /// background and replies; as the build ends Claude begins a turn of
    /// its own with 22 tool calls. On the host path, then under the wrapper
    /// (the same conversation, resumed): every tool shows, for at least
    /// toolHeld, and both paths tell the same states.
    @Test func aTurnClaudeBeginsItselfShowsEveryToolOnBothPaths() async throws {
        setenv("FAKE_CLAUDE_RECORDING", try Self.runfile("AGENT_SIMULATOR_RECORDING"), 1)
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        try await start()
        server.settings.nativeAgentsDialIn = false
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Agent Simulator", skipPermissions: true))
        let record = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))

        let host = try await run(session, says: "build it", until: "Own turn 1 done.")
        print("visor-e2e: host: \(Self.shown(host))")
        let onHost = toolsShown(host)
        #expect(onHost.missing.isEmpty, "on the host, every tool told: missing \(onHost.missing): \(Self.shown(host))")
        #expect(onHost.short.isEmpty, "on the host, each tool for at least \(Self.toolHeld) s: \(onHost.short)")

        server.settings.nativeAgentsDialIn = true
        server.restartAgent(record)
        _ = try #require(await dialledIn(session), "the wrapper started and dialled the driver\n\(said)")
        let wrapped = try await run(session, says: "build it again", until: "Own turn 2 done.")
        print("visor-e2e: wrapper: \(Self.shown(wrapped))")
        let underWrapper = toolsShown(wrapped)
        #expect(underWrapper.missing.isEmpty, "under the wrapper, every tool told: missing \(underWrapper.missing): \(Self.shown(wrapped))\n\(said)")
        #expect(underWrapper.short.isEmpty, "under the wrapper, each tool for at least \(Self.toolHeld) s: \(underWrapper.short)")
        #expect(sameStates(wrapped, as: host), "under the wrapper as on the host:\n host:    \(Self.shown(host))\n wrapper: \(Self.shown(wrapped))")
        server.stopAgent(record)
    }

    /// A server restarted while a tool runs under the wrapper: once the
    /// wrapper has dialled the new server, the client sees the tool still
    /// running, then the reply and idle; the session isn't left busy.
    @Test func aRestartWhileAToolRunsShowsItRunningThenIdle() async throws {
        setenv("FAKE_CLAUDE_RECORDING", try Self.runfile("LONG_TOOL_RECORDING"), 1)
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        defer { unsetenv("VISOR_AGENT_WRAPPER") }
        try await start()
        server.settings.nativeAgentsDialIn = true
        let session = UUID().uuidString.lowercased()
        client.send(.start(id: session, agent: .claude, cwd: "~", title: "Restart under a tool", skipPermissions: true))
        _ = try #require(await eventually { server.session(session) }, "the session started")
        client.send(.subscribe(session: session))
        client.send(.send(session: session, text: "wait on it"))
        let running = { (said: String) in said.hasPrefix("waiting tool:Bash") && said.contains("long-tool-1") }
        let before = await eventually(30) { client.timeline[session]?.contains { running($0.said) } == true ? true : nil }
        try #require(before == true, "the tool told as running: \(client.turns[session] ?? [])\n\(said)")

        try await restartServer()
        let record = try #require(server.session(session), "the session read back")
        _ = try #require(await dialledIn(session), "the wrapper dialled the new server's driver\n\(said)")
        client.send(.subscribe(session: session))
        let after = await eventually(5) { client.timeline[session]?.contains { running($0.said) } == true ? true : nil }
        #expect(after == true, "after the restart, the tool still running: \(Self.shown(spans(session, from: 0)))\n\(said)")
        let reply = await eventually(20) { client.replies(session, containing: "Replied to turn 1: wait on it").first }
        try #require(reply != nil, "the reply as a row\n\(said)")
        let idle = await eventually(10) { client.timeline[session]?.last?.said == "idle" ? true : nil }
        #expect(idle == true, "idle once the turn ended: \(Self.shown(spans(session, from: 0)))")
        #expect(!record.info.busy, "not left busy")
        print("visor-e2e: after the restart: \(Self.shown(spans(session, from: 0)))")
        server.stopAgent(record)
    }
}

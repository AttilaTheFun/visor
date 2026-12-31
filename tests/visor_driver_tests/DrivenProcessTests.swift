// A driven session's process (VisorDriver): what the session sends goes
// down the wrapper's stream, held while no wrapper is connected; what the
// wrapper says comes up as a harness's events, a turn's end last. A wrapper
// that said protocol 2 takes a hand-back, whose end is no failure.

import AgentProtocol
import ClaudeTranscript
@testable import VisorAgent
@testable import VisorDriver
import VisorProtocol
import Foundation
import Testing

@Suite @MainActor final class DrivenProcessTests {
    /// The first `count` events `process` gave for `messages` (each is
    /// given as the message is taken, so they wait in the stream).
    private func events(of process: DrivenProcess, after messages: [AgentProtocol_V1_WrapperMessage], count: Int) async -> [String] {
        for message in messages { process.take(message) }
        var said: [String] = []
        var iterator = process.events.makeAsyncIterator()
        while said.count < count, let event = await iterator.next() { said.append(Self.describe(event)) }
        return said
    }

    static func describe(_ event: AgentEvent) -> String {
        switch event {
        case .rows(let rows): "rows " + rows.map { "\($0.role.rawValue):\($0.text.isEmpty ? $0.activities.joined() : $0.text)" }.joined(separator: ",")
        case .busy(let busy): "busy \(busy)"
        case .thinking(let on): "thinking \(on)"
        case .toolStarted(_, let name, _, _): "tool \(name)"
        case .toolFinished: "tool done"
        case .activity(let label): "activity \(label ?? "-")"
        case .model(let model): "model \(model)"
        case .failure(let text): "failure \(text)"
        case .turnBegan: "began"
        case .neverBegun(let texts): "never begun " + texts.joined(separator: ",")
        case .delta: "words"
        case .context(let used, let limit): "context \(used) of \(limit.map(String.init) ?? "-")"
        case .compacted(let before): "compacted from \(before)"
        case .compacting(let since): "compacting since \(since.map { "\($0)" } ?? "-")"
        case .quiet(let since): "quiet since \(since.map { "\($0)" } ?? "-")"
        default: "other"
        }
    }

    /// What the agent ended without beginning is said, for the next one: not
    /// what it began (a row of the message's id), nor a command.
    @Test func testWhatItNeverBeganIsSaidAtItsEnd() async throws {
        let process = DrivenProcess()
        var sent: [AgentProtocol_V1_DriverMessage] = []
        _ = process.attach { sent.append($0) }
        for text in ["first", "second", "/goal clear", "third"] { try process.send(text) }
        let first = try #require(sent.first?.send.id)
        let said = await events(of: process, after: [
            .with { $0.entries = .with { $0.entries = [.with { $0.id = first; $0.role = .user; $0.text = "first" }] } },
            .with { $0.ended = "the harness ended" },
        ], count: 3)
        #expect(said == ["rows user:first", "never begun second,third", "failure The agent ended: the harness ended."])
        // Sent to it still, after its end.
        try process.send("late")
        #expect(await events(of: process, after: [], count: 1) == ["never begun late"])
    }

    /// A message begun whose row was lost with the line: the next
    /// connection's rows come before the end, so it was begun. One the
    /// wrapper says still waits is said as never begun; one it knows
    /// nothing of, or another wrapper had, never is: it may have been done.
    @Test func testAfterADropOnlyWhatStillWaitsIsSaidAsNeverBegun() async throws {
        let process = DrivenProcess()
        var sent: [AgentProtocol_V1_DriverMessage] = []
        let first = process.attach { sent.append($0) }
        for text in ["begun", "waiting", "lost"] { try process.send(text) }
        process.detach(first)
        try process.send("held")
        _ = process.attach { sent.append($0) }
        #expect(sent.map(\.send.text) == ["begun", "waiting", "lost", "held"], "nothing goes down twice")
        let begun = try #require(sent.first?.send.id)
        let said = await events(of: process, after: [
            .with { $0.entries = .with { $0.entries = [.with { $0.id = begun; $0.role = .user; $0.text = "begun" }] } },
            .with { $0.state = .with { $0.queued = ["waiting"] } },
            .with { $0.ended = "the harness ended" },
        ], count: 3)
        #expect(said == ["rows user:begun", "never begun waiting,held", "failure The agent ended: the harness ended."])
    }

    /// Whether it has begun all it was sent, asked while it's idle: not
    /// while one waits, in the wrapper or for a connection, nor before the
    /// wrapper has said what it does; and what a dropped line lost, once.
    @Test func testItSaysWhetherItHasBegunAllItWasSent() throws {
        let process = DrivenProcess()
        var sent: [AgentProtocol_V1_DriverMessage] = []
        func begin(_ index: Int) {
            process.take(.with { $0.entries = .with { $0.entries = [.with { $0.id = sent[index].send.id; $0.role = .user; $0.text = "x" }] } })
        }
        #expect(process.lostSends() == nil, "nothing connected")
        let first = process.attach { sent.append($0) }
        #expect(process.lostSends() == nil, "it hasn't said what it does")
        process.take(.with { $0.state = .init() })
        #expect(process.lostSends() == [])
        try process.send("one")
        #expect(process.lostSends() == nil, "not begun")
        begin(0)
        process.take(.with { $0.state = .with { $0.busy = true } })
        #expect(process.lostSends() == nil, "it works")
        process.take(.with { $0.state = .init() })
        #expect(process.lostSends() == [])
        try process.send("/compact")
        #expect(process.lostSends() == [], "a command may have no row")

        try process.send("lost")
        process.detach(first)
        try process.send("held")
        #expect(process.lostSends() == nil)
        _ = process.attach { sent.append($0) }
        process.take(.with { $0.state = .init() })
        #expect(process.lostSends() == nil, "the one held isn't begun")
        begin(3)
        #expect(process.lostSends() == ["lost"])
        #expect(process.lostSends() == ["lost"], "until it's settled")
        process.keepLost([])
        #expect(process.lostSends() == [])
        process.take(.with { $0.ended = "one" })
        #expect(process.lostSends() == nil, "it ended")
    }

    /// A runner's job queued again: another wrapper on the same process.
    /// What the one before had isn't put back at its end, and it is sent
    /// to as any agent that runs.
    @Test func testAnotherWrapperOnTheProcessStartsAfresh() async throws {
        let process = DrivenProcess()
        var sent: [AgentProtocol_V1_DriverMessage] = []
        let first = process.attach { sent.append($0) }
        try process.send("perhaps begun")
        process.detach(first)
        process.greeted(.init())
        let second = process.attach { sent.append($0) }
        #expect(await events(of: process, after: [.with { $0.state = .init() }, .with { $0.ended = "one" }], count: 2) == ["busy false", "failure The agent ended: one."])
        process.detach(second)
        process.greeted(.init())
        _ = process.attach { sent.append($0) }
        try process.send("to the next")
        #expect(sent.last?.send.text == "to the next")
    }

    /// Sent as the connection dropped, and its turn over by the next one:
    /// the turn's end is said, once. Not while something is left to begin.
    @Test func testATurnThatWentByWhileDisconnectedEnds() async throws {
        let process = DrivenProcess()
        var sent: [AgentProtocol_V1_DriverMessage] = []
        var line = process.attach { sent.append($0) }
        process.take(.with { $0.state = .init() })
        try process.send("quick")
        process.detach(line)
        line = process.attach { sent.append($0) }
        let row = AgentProtocol_V1_WrapperMessage.with { $0.entries = .with { $0.entries = [.with { $0.id = sent[0].send.id; $0.role = .user; $0.text = "quick" }] } }
        #expect(await events(of: process, after: [row, .with { $0.state = .init() }, .with { $0.state = .init() }, .with { $0.notice = "end" }], count: 3).filter { $0.hasPrefix("busy") } == ["busy false"])

        process.detach(line)
        try process.send("held")
        _ = process.attach { sent.append($0) }
        #expect(await events(of: process, after: [.with { $0.state = .init() }, .with { $0.ended = "one" }], count: 1).allSatisfy { !$0.hasPrefix("busy") })
    }

    /// Mid-turn as its connection dropped, it counts as working until its
    /// wrapper says otherwise.
    @Test func testATurnGoesOnWhenItsConnectionDrops() {
        let process = DrivenProcess()
        let first = process.attach { _ in }
        process.take(.with { $0.state = .init() })
        #expect(!process.heardWorking)
        process.take(.with { $0.state = .with { $0.busy = true } })
        #expect(process.heardWorking)
        process.detach(first)
        #expect(process.heardWorking, "its agent goes on")
        let second = process.attach { _ in }
        #expect(process.heardWorking, "nothing said yet")
        process.take(.with { $0.state = .init() })
        #expect(!process.heardWorking)
        process.detach(second)
        #expect(!process.heardWorking, "idle as it dropped")
    }

    /// A wrapper says of an agent that ended at work that its turn is over,
    /// and then that it ended: cut off all the same, and why.
    @Test func testAnAgentThatEndsAtWorkWasCutOff() {
        func ended(_ states: [Bool], notice: String? = nil) -> DrivenProcess {
            let process = DrivenProcess()
            _ = process.attach { _ in }
            for busy in states {
                if !busy, let notice { process.take(.with { $0.notice = notice }) }
                process.take(.with { $0.state = .with { $0.busy = busy; $0.background = [.with { $0.id = "s"; $0.type = "local_bash"; $0.description_p = "make" }] } })
            }
            #expect(!process.heardOut)
            process.take(.with { $0.ended = "status 137" })
            #expect(process.heardOut && process.backgroundAtItsEnd?.map(\.label) == ["make"])
            return process
        }
        let cut = ended([true, false])
        #expect(cut.heardWorking && !cut.finishedATurn && cut.cutOffWhy == "status 137.")
        let forMemory = ended([true, false], notice: "The system ended claude.")
        #expect(forMemory.heardWorking && forMemory.cutOffWhy == "The system ended claude.")
        // Its turn was over already: the wrapper says idle again as it ends.
        let idle = ended([true, false, false])
        #expect(!idle.heardWorking && idle.finishedATurn && idle.cutOffWhy == nil)
        let later = ended([true, false, true, false])
        #expect(later.heardWorking && later.finishedATurn, "its second turn")
    }

    /// A command typed with a space before it is still one.
    @Test func testACommandAfterASpaceIsNeverSaidAsNeverBegun() async throws {
        let process = DrivenProcess()
        _ = process.attach { _ in }
        try process.send(" /compact")
        #expect(await events(of: process, after: [.with { $0.ended = "one" }], count: 1) == ["failure The agent ended: one."])
    }

    @Test func testWhatTheWrapperSaysComesUpAsAHarnesssEvents() async {
        let process = DrivenProcess()
        var working = AgentProtocol_V1_EphemeralState()
        working.busy = true
        working.model = "claude-opus"
        working.tools = [.with { $0.id = "t1"; $0.name = "Bash"; $0.label = "Bash: ls" }]
        working.activity = "Bash: ls"
        let messages: [AgentProtocol_V1_WrapperMessage] = [
            .with { $0.state = working },
            .with { $0.entries = .with { $0.entries = [.with { $0.id = "r1"; $0.role = .assistant; $0.text = "Hello" }] } },
            .with { $0.state = .init() },
        ]
        // A turn the wrapper says is running has begun: no longer sending.
        let said = await events(of: process, after: messages, count: 9)
        #expect(said == ["tool Bash", "activity Bash: ls", "model claude-opus", "busy true", "began", "rows assistant:Hello",
                              "tool done", "activity -", "busy false"])
    }

    /// Words begun are a streamed piece, told once until they stop; a
    /// tool's label, come after its call began, is the same call told again.
    @Test func testRespondingIsAPieceOfWordsAndALabelTheSameCallAgain() async {
        let process = DrivenProcess()
        func state(_ change: (inout AgentProtocol_V1_EphemeralState) -> Void) -> AgentProtocol_V1_WrapperMessage {
            var state = AgentProtocol_V1_EphemeralState()
            state.busy = true
            change(&state)
            return .with { $0.state = state }
        }
        let messages: [AgentProtocol_V1_WrapperMessage] = [
            state { $0.thinking = true },
            state { $0.responding = true },
            state { $0.responding = true },
            state { $0.tools = [.with { $0.id = "t1"; $0.name = "Bash"; $0.label = "Bash" }] },
            // The call's row, with its input: its line from here on is
            // made from it, as the host path makes it.
            .with { $0.entries = .with { $0.entries = [.with {
                $0.id = "t1"; $0.role = .assistant; $0.activities = ["Bash: ls"]
                $0.toolUse = .with { $0.id = "t1"; $0.name = "Bash"; $0.inputJson = #"{"command":"ls"}"# }
            }] } },
            state { $0.tools = [.with { $0.id = "t1"; $0.name = "Bash"; $0.label = "Bash: ls" }] },
            state { $0.responding = true },
        ]
        let said = await events(of: process, after: messages, count: 9)
        #expect(said == ["thinking true", "busy true", "began", "thinking false", "words", "tool Bash", "rows assistant:Bash: ls", "tool Bash",
                         "words"])
    }

    /// A wrapper whose connection dropped mid-turn: the session's turn
    /// ended with it, and the next connection's state (the same tool still
    /// running) is told whole again, not only what changed.
    @Test func testAReconnectedWrappersRunningToolIsToldAgain() async {
        let process = DrivenProcess()
        var working = AgentProtocol_V1_EphemeralState()
        working.busy = true
        working.thinking = true
        working.tools = [.with { $0.id = "t1"; $0.name = "mcp__nimbus__exec"; $0.label = "mcp__nimbus__exec" }]
        let first = process.attach { _ in }
        process.take(.with { $0.state = working })
        process.detach(first)
        _ = process.attach { _ in }
        process.take(.with { $0.state = working })
        var said: [String] = []
        var iterator = process.events.makeAsyncIterator()
        while said.count < 9, let event = await iterator.next() { said.append(Self.describe(event)) }
        #expect(said == ["thinking true", "tool mcp__nimbus__exec", "busy true", "began", "busy false",
                         "thinking true", "tool mcp__nimbus__exec", "busy true", "began"], "\(said)")
    }

    /// A task list's call (TodoWrite) is its list once its row brings its
    /// input, never a tool waited on, as on the host path.
    @Test func testATaskListsCallIsItsList() async {
        let process = DrivenProcess()
        var working = AgentProtocol_V1_EphemeralState()
        working.busy = true
        working.tools = [.with { $0.id = "w1"; $0.name = "TodoWrite"; $0.label = "TodoWrite" }]
        let row: AgentProtocol_V1_WrapperMessage = .with { $0.entries = .with { $0.entries = [.with {
            $0.id = "w1"; $0.role = .assistant; $0.activities = ["TodoWrite"]
            $0.toolUse = .with {
                $0.id = "w1"; $0.name = "TodoWrite"
                $0.inputJson = #"{"todos":[{"content":"Build","status":"in_progress","activeForm":"Building"},{"content":"Test","status":"pending"}]}"#
            }
        }] } }
        process.take(.with { $0.state = working })
        process.take(row)
        working.tools[0].label = "TodoWrite: Build"
        process.take(.with { $0.state = working })
        var tasks: [TaskItem]?
        var iterator = process.events.makeAsyncIterator()
        var said: [String] = []
        while said.count < 4, let event = await iterator.next() {
            if case .toolStarted(_, _, _, let list) = event { tasks = list }
            said.append(Self.describe(event))
        }
        #expect(said == ["busy true", "began", "rows assistant:TodoWrite", "tool TodoWrite"], "not before its list came: \(said)")
        #expect(tasks == [TaskItem(title: "Building", state: .active), TaskItem(title: "Test", state: .pending)])
    }

    /// A compaction (agent_protocol 0.8.0): its size after, when Claude
    /// gave it, is the context at once; without it, compacted from its size
    /// before, until the next reply's usage.
    @Test func testACompactionIsTheContextsSizeAfterOrCompactedFromBefore() async {
        let process = DrivenProcess()
        func state(_ change: (inout AgentProtocol_V1_EphemeralState) -> Void) -> AgentProtocol_V1_WrapperMessage {
            var state = AgentProtocol_V1_EphemeralState()
            state.contextLimit = 1_000_000
            change(&state)
            return .with { $0.state = state }
        }
        let messages: [AgentProtocol_V1_WrapperMessage] = [
            state { $0.contextUsed = 918_000 },
            state { $0.contextCompacted = 918_000 },
            state { $0.contextUsed = 15_784 },
            state { $0.contextUsed = 700_000 },
            state { $0.contextUsed = 15_000 },
        ]
        let said = await events(of: process, after: messages, count: 5)
        #expect(said == ["context 918000 of 1000000", "compacted from 918000", "context 15784 of 1000000",
                         "context 700000 of 1000000", "context 15000 of 1000000"])
    }

    /// While it goes on (agent_protocol 0.27.0): since when, once; and once
    /// when it is over.
    @Test func testACompactionGoingOnIsSaidAsItBeginsAndEnds() async {
        let process = DrivenProcess()
        func state(_ since: Int64, thinking: Bool = false) -> AgentProtocol_V1_WrapperMessage {
            .with { $0.state = .with { $0.compactingSince = since; $0.thinking = thinking } }
        }
        let said = await events(of: process, after: [state(1_500), state(1_500), state(0), state(0, thinking: true)], count: 3)
        #expect(said == ["compacting since 1.5", "compacting since -", "thinking true"])
    }

    /// A long silence is said since when, once, and that it is over.
    @Test func testALongSilenceIsSaidAsItIsHeardOfAndEnds() async {
        let process = DrivenProcess()
        func state(_ since: Int64, thinking: Bool = false) -> AgentProtocol_V1_WrapperMessage {
            .with { $0.state = .with { $0.quietSince = since; $0.thinking = thinking } }
        }
        let said = await events(of: process, after: [state(1_500), state(1_500), state(0), state(0, thinking: true)], count: 3)
        #expect(said == ["quiet since 1.5", "quiet since -", "thinking true"])
    }

    @Test func testWhatIsSentWaitsForAWrapperThenGoesDown() throws {
        let process = DrivenProcess()
        try process.send("first")
        process.interrupt()
        var down: [AgentProtocol_V1_DriverMessage] = []
        let connection = process.attach { down.append($0) }
        #expect(down.count == 2, "what waited, in order")
        #expect((down.first?.send.text) == "first")
        try process.send("second")
        #expect((down.last?.send.text) == "second")
        process.detach(connection)
        try process.send("third")
        #expect(down.count == 3, "held again once the wrapper is gone")
    }

    /// A prompt with nothing to show of its input (an MCP tool that takes
    /// none, pilot 2's Shireworks `status`) names its tool, not a blank line.
    @Test func testAPromptWithNoInputNamesItsTool() {
        let status = DrivenProcess.prompt(.with { $0.id = "p1"; $0.tool = "mcp__shireworks__status"; $0.inputJson = "{}" })
        #expect(status.summary == "shireworks › status")
        let other = DrivenProcess.prompt(.with { $0.id = "p2"; $0.tool = "Tidy"; $0.inputJson = "{}" })
        #expect(other.summary == "Tidy")
        let given = DrivenProcess.prompt(.with { $0.id = "p3"; $0.tool = "mcp__shireworks__lease"; $0.summary = "mac"; $0.inputJson = "{}" })
        #expect(given.summary == "mac", "the wrapper's own line, when it has one")
    }

    /// The wrapper's permission prompts (agent_protocol#10): each shown
    /// once as the session's pending approval, however often it is asked;
    /// the person's answer down to the wrapper, once, and again to a wrapper
    /// that asks again (its answer lost with a connection); withdrawn, or
    /// gone with the connection, no longer shown.
    @Test func testAWrappersApprovalsAreTheSessionsAndItsAnswersGoBack() async {
        let process = DrivenProcess()
        var down: [AgentProtocol_V1_DriverMessage] = []
        let connection = process.attach { down.append($0) }
        let bash = AgentProtocol_V1_WrapperMessage.with { $0.approval = .with {
            $0.id = "p1"; $0.tool = "Bash"; $0.summary = "ls -la"; $0.inputJson = #"{"command":"ls -la"}"#; $0.toolUseID = "tu1"
        } }
        let question = AgentProtocol_V1_WrapperMessage.with { $0.approval = .with {
            $0.id = "p2"; $0.tool = "AskUserQuestion"
            $0.inputJson = #"{"questions":[{"question":"Which one?","header":"Pick","options":[{"label":"A","description":"a"},{"label":"B"}],"multiSelect":false}]}"#
        } }
        let shown = await prompts(of: process, after: [bash, bash, question, .with { $0.approvalWithdrawn = "p9" }], count: 2)
        #expect(shown.map(\.id) == ["p1", "p2"], "each once, a withdrawal of nothing nothing")
        #expect(shown.first == ApprovalRequest(id: "p1", tool: "Bash", summary: "ls -la"))
        #expect((shown.last?.questions?.first?.question) == "Which one?")
        #expect((shown.last?.questions?.first?.options.map(\.label)) == ["A", "B"])
        #expect((shown.last?.summary) == "Which one?")

        #expect(process.decide("p1", allow: true, answers: nil))
        #expect(!process.decide("p1", allow: true, answers: nil), "answered once")
        #expect(!process.decide("nobody", allow: false, answers: nil))
        #expect((down.last?.approval) == .with { $0.requestID = "p1"; $0.allow = true })
        #expect(process.decide("p2", allow: true, answers: ["Which one?": "B"]))
        let answered = parseJSON(down.last?.approval.updatedInputJson ?? "")
        #expect((answered?["answers"]["Which one?"].string) == "B")
        #expect((answered?["questions"][0]["question"].string) == "Which one?", "the input as asked, with its answers")

        // Asked again (a reconnect lost the answer): answered again, not shown.
        process.take(bash)
        #expect((down.last?.approval) == .with { $0.requestID = "p1"; $0.allow = true })
        #expect(down.count == 3)

        let edit = AgentProtocol_V1_WrapperMessage.with { $0.approval = .with { $0.id = "p3"; $0.tool = "Edit"; $0.summary = "/a" } }
        _ = await prompts(of: process, after: [edit], count: 1)
        #expect(process.decide("p3", allow: false, answers: nil))
        #expect((down.last?.approval) == .with { $0.requestID = "p3"; $0.reason = "The user denied this from Visor." })

        // Withdrawn by the agent, or gone with its connection: no longer shown.
        let write = AgentProtocol_V1_WrapperMessage.with { $0.approval = .with { $0.id = "p4"; $0.tool = "Write" } }
        let read = AgentProtocol_V1_WrapperMessage.with { $0.approval = .with { $0.id = "p5"; $0.tool = "Read" } }
        let events = await withdrawals(of: process, after: [write, .with { $0.approvalWithdrawn = "p4" }, read]) { process.detach(connection) }
        #expect(events == ["asked p4", "withdrawn p4", "asked p5", "withdrawn p5"])
        #expect(!process.decide("p5", allow: true, answers: nil), "gone with its connection: asked again on the next")
    }

    /// The prompts `process` showed for `messages`, the first `count`.
    private func prompts(of process: DrivenProcess, after messages: [AgentProtocol_V1_WrapperMessage], count: Int) async -> [ApprovalRequest] {
        for message in messages { process.take(message) }
        var shown: [ApprovalRequest] = []
        var iterator = process.events.makeAsyncIterator()
        while shown.count < count, let event = await iterator.next() {
            if case .question(let request) = event { shown.append(request) }
        }
        return shown
    }

    /// What `process` said of its prompts, asked and withdrawn, for
    /// `messages` and then `then`.
    private func withdrawals(of process: DrivenProcess, after messages: [AgentProtocol_V1_WrapperMessage],
                             then: () -> Void) async -> [String] {
        for message in messages { process.take(message) }
        then()
        var said: [String] = []
        var iterator = process.events.makeAsyncIterator()
        while said.count < 4, let event = await iterator.next() {
            switch event {
            case .question(let request): said.append("asked \(request.id)")
            case .withdrawn(let id): said.append("withdrawn \(id)")
            default: break
            }
        }
        return said
    }

    @Test func testAProtocolTwoWrapperTakesAHandBackWhoseEndIsNoFailure() async {
        let process = DrivenProcess()
        #expect(!process.takesHandBack, "no hello yet")
        process.wrapperProtocol = 1
        #expect(!process.takesHandBack, "an older wrapper is told to stop")
        process.wrapperProtocol = 2
        #expect(process.takesHandBack)
        process.handBack()
        var down: [AgentProtocol_V1_DriverMessage] = []
        _ = process.attach { down.append($0) }
        #expect(down.count == 1 && { if case .handBack = down[0].message { true } else { false } }(), "held for its wrapper, then sent")
        let said = await events(of: process, after: [.with { $0.state = .with { $0.busy = true } }, .with { $0.ended = "the harness ended" },
                                                     .with { $0.state = .with { $0.busy = true } }], count: 5)
        #expect(said == ["busy true", "began", "busy false", "busy true", "began"], "its end told as idle, never as a failure")
    }

    @Test func testAWrappersRowBecomesVisorsRow() {
        let row = DrivenProcess.row(.with { $0.id = "u1"; $0.role = .user; $0.text = "Hi"; $0.activities = ["a"] })
        #expect(row == TranscriptEntry(id: "u1", role: .user, text: "Hi", activities: ["a"]))
    }

    /// A wrapper's rows with their detail (agent_protocol 0.10.0) make the
    /// rows the host path makes of the same turn in Claude's file
    /// (TranscriptAssembler): a message's blocks back together as one row,
    /// a new one when words follow calls, each result a row of its own,
    /// whichever way they come, and once however often they come.
    @Test func testAWrappersDetailedRowsAreTheHostPathsRows() {
        func record(_ uuid: String, _ kind: ClaudeRecord.Kind) -> ClaudeRecord { ClaudeRecord(uuid: uuid, kind: kind, timestamp: nil) }
        func assistant(_ message: String, _ blocks: [ClaudeBlock]) -> ClaudeRecord.Kind {
            .assistant(messageID: message, blocks: blocks, stopReason: nil, model: nil, usage: nil)
        }
        // The host's: Claude's file, a line a block.
        let file = [
            record("a1", assistant("msg_1", [.thinking])),
            record("a2", assistant("msg_1", [.text("Let me look.")])),
            record("a3", assistant("msg_1", [.toolUse(id: "toolu_1", name: "Bash", inputJSON: #"{"command":"ls\nwc -l","description":"List"}"#)])),
            record("a4", assistant("msg_1", [.text("And then:")])),
            record("a5", assistant("msg_1", [.toolUse(id: "toolu_2", name: "Grep", inputJSON: #"{"pattern":"TODO"}"#)])),
            record("u1", .toolResult(toolUseID: "toolu_2", text: String(repeating: "r", count: 500), images: [], isError: false)),
            record("a6", assistant("msg_2", [.text("Done.")])),
        ]
        let host = TranscriptAssembler.rows(in: file)
        // The wrapper's: agent-wrapper 0.10.0's rows of the same turn.
        let entries: [AgentProtocol_V1_TranscriptEntry] = [
            .with { $0.id = "msg_1-1"; $0.role = .assistant; $0.messageID = "msg_1"; $0.text = "Let me look."; $0.thinking = "Hmm." },
            .with {
                $0.id = "toolu_1"; $0.role = .assistant; $0.messageID = "msg_1"; $0.activities = ["Bash: ls"]
                $0.toolUse = .with { $0.id = "toolu_1"; $0.name = "Bash"; $0.inputJson = #"{"command":"ls\nwc -l","description":"List"}"# }
            },
            .with { $0.id = "msg_1-3"; $0.role = .assistant; $0.messageID = "msg_1"; $0.text = "And then:" },
            .with {
                $0.id = "toolu_2"; $0.role = .assistant; $0.messageID = "msg_1"; $0.activities = ["Grep: TODO"]
                $0.toolUse = .with { $0.id = "toolu_2"; $0.name = "Grep"; $0.inputJson = #"{"pattern":"TODO"}"# }
            },
            .with {
                $0.id = "u1"; $0.role = .tool; $0.toolName = "tool_result"; $0.text = String(repeating: "r", count: 400)
                $0.toolResult = .with { $0.toolUseID = "toolu_2"; $0.text = String(repeating: "r", count: 500); $0.size = 500 }
            },
            .with { $0.id = "msg_2-0"; $0.role = .assistant; $0.messageID = "msg_2"; $0.text = "Done." },
        ]
        // As they come, a row a message; and again, as after a reconnection.
        var rows = DrivenRows()
        var shown: [TranscriptEntry] = []
        for entry in entries + entries {
            for row in rows.rows(for: [entry], harness: "claude") {
                if let index = shown.firstIndex(where: { $0.id == row.id }) { shown[index] = row } else { shown.append(row) }
            }
        }
        #expect(shown == host, "the host's rows: \(host)")
        #expect(shown.map(\.id) == ["msg_1", "msg_1#1", "tool-file-u1", "msg_2"])
        #expect(shown.first?.activities == ["Bash: ls"], "a call's line as the host path makes it, from its input")
        // All at once, as a connection's first rows: the same.
        var again = DrivenRows()
        #expect(again.rows(for: entries, harness: "claude") == host)
    }

    /// `/goal <condition>` as the wrapper passes it on (the message alone):
    /// its card under it, as the agent's log once gave it; `/goal clear`,
    /// `pause` and the like, and any other message, the message alone.
    @Test func testAGoalsCommandHasItsCard() {
        var rows = DrivenRows()
        let set = rows.rows(for: [.with { $0.id = "u1"; $0.role = .user; $0.text = "/goal  All tests pass " }], harness: "claude")
        #expect(set == [TranscriptEntry(id: "u1", role: .user, text: "/goal  All tests pass "),
                        TranscriptEntry(id: "goal-u1", role: .tool, text: "All tests pass", toolName: "goal")])
        for text in ["/goal clear", "/goal pause", "/goal resume", "/goal", "/goalkeeper", "Set a goal"] {
            #expect(rows.rows(for: [.with { $0.id = "u2"; $0.role = .user; $0.text = text }], harness: "claude").count == 1, "\(text)")
        }
    }

    /// Codex's calls by their lines, as Visor reads them from its rollout;
    /// a wrapper's rows without detail as they were.
    @Test func testCodexsCallsByTheirLinesAndAnOlderWrappersRowsAsTheyWere() {
        var rows = DrivenRows()
        let codex = rows.rows(for: [
            .with { $0.id = "msg_1"; $0.role = .assistant; $0.messageID = "msg_1"; $0.text = "I'll list them."; $0.thinking = "Listing" },
            .with {
                $0.id = "c1"; $0.role = .assistant; $0.messageID = "msg_1"; $0.activities = ["Edit: A.swift, README.md"]
                $0.toolUse = .with { $0.id = "c1"; $0.name = "Edit"; $0.inputJson = #"{"file_path":"/work/A.swift"}"# }
            },
        ], harness: "codex")
        #expect(codex == [TranscriptEntry(id: "msg_1", role: .assistant, text: "I'll list them.", activities: ["Edit: A.swift, README.md"])])
        let older = rows.rows(for: [.with { $0.id = "msg_9-0"; $0.role = .assistant; $0.text = "Hi" },
                                    .with { $0.id = "toolu_9"; $0.role = .assistant; $0.activities = ["Bash: ls"] }], harness: "claude")
        #expect(older == [TranscriptEntry(id: "msg_9-0", role: .assistant, text: "Hi"),
                          TranscriptEntry(id: "toolu_9", role: .assistant, text: "", activities: ["Bash: ls"])])
    }
}

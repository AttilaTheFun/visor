// A session's agent run under agent_protocol's wrapper, as the server sees
// it: an AgentProcess whose other end is the wrapper's stream (AgentDriver).
// What the session sends goes down it (held while no wrapper is connected,
// and sent when one is); what the wrapper says comes up as the events a
// harness here would give, its rows as `.rows`. One per session, kept
// across the wrapper's reconnections. Its permission prompts (the agent's
// `mcp__visor__approve`, asked by its wrapper as WrapperMessage.approval)
// are the session's pending approval, as a prompt here is, and the
// person's answer goes back as DriverMessage.approval. A wrapper that said
// protocol 2 or more in its hello takes a hand-back (DriverMessage.hand_back:
// HandingBackProcess), which moveBack asks of it.

import AgentProtocol
import ClaudeTranscript
import Foundation
import VisorAgent
import VisorProtocol
import VisorServer
import VisorSystem

@MainActor
final class DrivenProcess: HandingBackProcess {
    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    var skipPermissions = false
    var model: String?
    var effort: String?
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }

    /// The connected wrapper's way down, and its connection's id.
    private var down: (id: UUID, send: (AgentProtocol_V1_DriverMessage) -> Void)?
    /// What waits for a wrapper to connect.
    private var held: [AgentProtocol_V1_DriverMessage] = []
    /// What the wrapper last said it was doing: each change told once.
    private var last = AgentProtocol_V1_EphemeralState()
    /// The tool calls told as running, by id: the line each was told with
    /// (a task list's, its list's tasks).
    private var toldTools: [String: String] = [:]
    /// Claude's calls' names and inputs, by id, from the rows of the turn
    /// under way (the row of a call comes before the state that labels it):
    /// what a call's line is made from, as the host path makes it.
    private var inputs: [String: (name: String, input: [String: Any])] = [:]
    /// The permission prompts shown and not yet answered, by id: what each
    /// asked (an AskUserQuestion's input takes its answers).
    private var asking: [String: AgentProtocol_V1_ApprovalRequest] = [:]
    /// The latest answers given, by id: a prompt asked again (its answer
    /// lost with a connection) is answered again, not shown twice.
    private var answered: [(id: String, approval: AgentProtocol_V1_Approval)] = []
    /// How many answers are kept for that.
    static let answersKept = 32
    /// What its wrapper said it understands in its latest hello
    /// (WrapperHello.protocol): 2, a hand-back too. 0 until one has said.
    var wrapperProtocol: Int32 = 0
    /// Whether it was asked to hand its session back: its agent's end is
    /// then the hand-back's, not a failure.
    private(set) var handingBack = false
    /// The harness its wrapper runs ("claude", "codex"), as its hello said
    /// (WrapperHello's spec): Claude's calls' lines are made here, as the
    /// host's are (ClaudeToolLine); another's are its wrapper's.
    var harness = ""
    /// Its rows, made as the host path makes them from the harness's file
    /// (DrivenRows), and the pictures coming up for them.
    private var made = DrivenRows()

    init() {
        (events, continuation) = AsyncStream.makeStream()
    }

    // MARK: - The session's side

    func send(_ text: String) throws {
        // To an agent that has ended already: nobody's to begin.
        guard !ended else { return neverBegun([text]) }
        let id = UUID().uuidString.lowercased()
        unbegun.append((id, text, down?.id))
        turnOwed = true
        deliver(.with { $0.send = .with { $0.id = id; $0.text = text } })
    }

    /// What was sent and the wrapper hasn't begun, oldest first, each with
    /// the connection it went down (nil while held for one). The wrapper
    /// begins one, whatever its harness, with a row of the message's own
    /// id, before the harness has it; one sent during a turn waits in the
    /// wrapper for the turn's end.
    private var unbegun: [(id: String, text: String, connection: UUID?)] = []
    /// Whether something was sent since a turn was last said to begin or
    /// end: the session counts itself working from the moment it sends.
    private var turnOwed = false
    /// Whether its connection or its agent ended in the middle of a turn,
    /// and nothing was heard since.
    private var cutOff = false
    /// Whether the message before said its turn was over. A wrapper says so
    /// of an agent that ended too, just before it says that it ended.
    private var turnJustOver = false
    private(set) var finishedATurn = false
    /// What its wrapper last said it or the system ended for memory, and when.
    private var endedForMemory: (words: String, at: ContinuousClock.Instant)?
    private(set) var cutOffWhy: String?
    private(set) var backgroundAtItsEnd: [StatusItem]?

    var backgroundSaid: [StatusItem]? { stateTold ? last.background.map(Self.backgroundItem) : nil }

    var heardOut: Bool { down == nil || ended }

    var heardWorking: Bool { cutOff || last.busy }

    func takeBackHeld() -> [String] {
        let waiting = unbegun.filter { $0.connection == nil }
        unbegun.removeAll { $0.connection == nil }
        held.removeAll { message in waiting.contains { $0.id == message.send.id } }
        return waiting.map(\.text)
    }

    /// Whether the wrapper has said its agent ended.
    private var ended = false

    /// A wrapper said hello: its agent runs, whatever became of one before
    /// it (a runner's job queued again has the same process).
    func greeted(_ hello: AgentProtocol_V1_WrapperHello) {
        wrapperProtocol = hello.protocol
        harness = hello.spec.harness
        ended = false
        if let bytes = memoryLimitWaiting {
            memoryLimitWaiting = nil
            setMemoryLimit(bytes)
        }
    }

    /// A limit set before any wrapper had said what it takes.
    private var memoryLimitWaiting: UInt64?

    /// The connected wrapper's first state, after all its rows: what went
    /// down an earlier connection and has no row waits in the wrapper only
    /// if the state says so. Otherwise it was lost with that connection, or
    /// another wrapper had it and may have begun it: never put back by
    /// itself, since it could be done twice.
    private func settleEarlier(_ state: AgentProtocol_V1_EphemeralState) {
        unbegun.removeAll {
            guard $0.connection != down?.id, !state.queued.contains($0.text) else { return false }
            lost.append($0.text)
            return true
        }
    }

    /// What `settleEarlier` found lost with its connection, until it's settled.
    private var lost: [String] = []

    /// (A command may be taken with no row: it says nothing here.)
    func lostSends() -> [String]? {
        guard down != nil, stateTold, !ended, !last.busy, last.queued.isEmpty, held.isEmpty,
              unbegun.allSatisfy({ SessionRecord.isCommand($0.text) }) else { return nil }
        return lost.filter { !SessionRecord.isCommand($0) }
    }

    func keepLost(_ messages: [String]) { lost = messages }

    /// Said, but for a slash command: a harness may take one with no row.
    private func neverBegun(_ texts: [String]) {
        let messages = texts.filter { !SessionRecord.isCommand($0) }
        if !messages.isEmpty { continuation.yield(.neverBegun(messages)) }
    }

    /// Nothing to start: the wrapper runs the agent, wherever it is.
    func start() throws {}

    func interrupt() { deliver(.with { $0.interrupt = .init() }) }

    func stop() { deliver(.with { $0.stop = .init() }) }

    func end(within deadline: Duration) async { stop() }

    var takesHandBack: Bool { wrapperProtocol >= 2 }

    var takesModelLive: Bool { wrapperProtocol >= 3 }

    /// Side questions sent down and not yet answered, by id.
    private var sides: [String: CheckedContinuation<String, any Error>] = [:]

    /// A question on the side (`/btw`), asked of its wrapper
    /// (DriverMessage.side_question, agent_protocol 0.14.0), which asks its
    /// harness as the host path does; its answer comes back as
    /// WrapperMessage.side_answer. An older wrapper is never asked.
    func askSide(_ question: String, after earlier: [SideQuestion]) async throws -> String {
        guard wrapperProtocol >= 4 else {
            throw AgentProcessError.declined("This agent's wrapper takes no side questions: it is older than agent_protocol 0.14.0.")
        }
        let id = UUID().uuidString.lowercased()
        let exchanges: [AgentProtocol_V1_SideExchange] = earlier.compactMap { side in
            side.answer.map { answer in .with { $0.question = side.question; $0.answer = answer } }
        }
        return try await withCheckedThrowingContinuation { done in
            sides[id] = done
            deliver(.with { $0.sideQuestion = .with { $0.id = id; $0.question = question; $0.earlier = exchanges } })
        }
    }

    /// Every side question still waiting, answered with why not.
    private func abandonSides(_ why: String) {
        let waiting = sides.values
        sides = [:]
        for done in waiting { done.resume(throwing: AgentProcessError.declined(why)) }
    }

    func setMemoryLimit(_ bytes: UInt64) {
        // Its wrapper hasn't dialled in yet: what it takes isn't known.
        guard wrapperProtocol > 0 else { return memoryLimitWaiting = bytes }
        guard wrapperProtocol >= 5 else { return }
        deliver(.with { $0.memoryLimit = bytes })
    }

    func changeModel(_ model: String?, effort: String?) {
        deliver(.with { $0.model = .with { $0.model = model ?? ""; $0.effort = effort ?? "" } })
    }

    func handBack() {
        handingBack = true
        deliver(.with { $0.handBack = .init() })
    }

    // MARK: - The wrapper's side

    /// Whether a wrapper is connected now: its stream is live.
    var isAttached: Bool { down != nil }

    /// Whether the connected wrapper has said what it is doing since it
    /// connected (its first state follows its hello and rows): until then
    /// the session's turn isn't known.
    private(set) var stateTold = false
    /// When the connected wrapper last said its turn is idle (a state not
    /// busy): nil until it has, since it connected.
    private(set) var idleSaidAt: ContinuousClock.Instant?
    /// When the connected wrapper last said a turn is running (a state
    /// busy): nil until it has, since it connected.
    private(set) var turnSaidAt: ContinuousClock.Instant?

    /// A wrapper connected: what it is sent from now on, and what waited.
    func attach(_ send: @escaping (AgentProtocol_V1_DriverMessage) -> Void) -> UUID {
        let id = UUID()
        down = (id, send)
        stateTold = false
        idleSaidAt = nil
        turnSaidAt = nil
        for index in unbegun.indices where unbegun[index].connection == nil { unbegun[index].connection = id }
        let waiting = held
        held = []
        for message in waiting { send(message) }
        return id
    }

    /// The connection `id` ended: sent nothing more until the next. Its
    /// prompts go with it: a wrapper that dials again asks those still
    /// waiting again.
    func detach(_ id: UUID) {
        guard down?.id == id else { return }
        down = nil
        stateTold = false
        idleSaidAt = nil
        turnSaidAt = nil
        for prompt in asking.keys.sorted() { continuation.yield(.withdrawn(prompt)) }
        asking = [:]
        if last.busy {
            cutOff = true
            continuation.yield(.busy(false))
            turnOwed = false
        }
        // Its turn ended with it (the session's turn cleared): what the
        // next connection says it is doing is told whole, its tools, its
        // thinking and its words, not only what changed since. What it
        // said of its model and context stands.
        var kept = AgentProtocol_V1_EphemeralState()
        kept.model = last.model
        kept.contextUsed = last.contextUsed
        kept.contextLimit = last.contextLimit
        kept.contextCompacted = last.contextCompacted
        last = kept
        toldTools = [:]
    }

    /// The person's answer to a prompt the wrapper asked: down to it (or
    /// held for its next connection). False for one it didn't ask.
    func decide(_ request: String, allow: Bool, answers: [String: String]?) -> Bool {
        guard let asked = asking.removeValue(forKey: request) else { return false }
        let approval = Self.approval(of: asked, allow: allow, answers: answers)
        answered.append((request, approval))
        if answered.count > Self.answersKept { answered.removeFirst(answered.count - Self.answersKept) }
        deliver(.with { $0.approval = approval })
        return true
    }

    /// One thing the wrapper said.
    func take(_ message: AgentProtocol_V1_WrapperMessage) {
        let justOver = turnJustOver
        turnJustOver = false
        if justOver {
            if case .ended = message.message { cutOff = true } else { finishedATurn = true }
        }
        switch message.message {
        case .entries(let rows):
            if !unbegun.isEmpty {
                let begun = Set(rows.entries.map(\.id))
                unbegun.removeAll { begun.contains($0.id) }
            }
            for row in rows.entries where row.hasToolUse && !row.toolUse.id.isEmpty {
                let input = (try? JSONSerialization.jsonObject(with: Data(row.toolUse.inputJson.utf8))) as? [String: Any]
                inputs[row.toolUse.id] = (row.toolUse.name, input ?? [:])
            }
            let made = self.made.rows(for: rows.entries, harness: harness)
            if !made.isEmpty { continuation.yield(.rows(made)) }
        case .image(let part):
            self.made.take(part)
        case .sideAnswer(let answered):
            guard let done = sides.removeValue(forKey: answered.id) else { return }
            if answered.failure.isEmpty {
                done.resume(returning: answered.answer)
            } else {
                done.resume(throwing: AgentProcessError.declined(answered.failure))
            }
        case .notice(let words):
            // What its memory guard stopped (agent_protocol 0.14.0), as the
            // host's agent host says it.
            endedForMemory = (words, .now)
            continuation.yield(.notice(words))
        case .modelRefused(let refused):
            // A model change its harness didn't take (agent_protocol 0.22.0).
            continuation.yield(.modelRefused(refused.model, reason: refused.reason))
        case .failure(let words):
            // A turn ended in error (agent_protocol 0.11.0): said as the
            // host path says it, Claude's "Please run /login" among them.
            continuation.yield(.failure(words))
        case .state(let state):
            cutOff = false
            turnJustOver = last.busy && !state.busy
            let first = !stateTold
            if first { settleEarlier(state) }
            if state.busy != last.busy { turnOwed = false }
            tell(state)
            // Sent as the connection dropped, and nothing left to begin: it
            // was lost, or its turn came and went meanwhile. No turn's end
            // will follow, so this is it, or the session works for ever.
            if first, turnOwed, !state.busy, state.queued.isEmpty, unbegun.isEmpty {
                continuation.yield(.busy(false))
                turnOwed = false
            }
            stateTold = down != nil
            if down != nil { if state.busy { turnSaidAt = .now } else { idleSaidAt = .now } }
        case .ended(let why):
            abandonSides("The agent ended before it answered.")
            if last.busy { cutOff = true }
            if cutOff {
                // Of a build ended earlier in the turn the agent has heard itself.
                let forMemory = endedForMemory.flatMap { ContinuousClock.now - $0.at < .seconds(5) ? $0.words : nil }
                cutOffWhy = forMemory ?? why + "."
            }
            backgroundAtItsEnd = last.background.map(Self.backgroundItem)
            tell(.init())
            ended = true
            neverBegun(unbegun.map(\.text))
            unbegun = []
            // Handed back, its end is the move back's, which says so.
            if !handingBack { continuation.yield(.failure("The agent ended: \(why).")) }
        case .approval(let request):
            ask(request)
        case .approvalWithdrawn(let id):
            guard asking.removeValue(forKey: id) != nil else { return }
            continuation.yield(.withdrawn(id))
        case .hello(let hello):
            harness = hello.spec.harness
        case .sessionID, .mcp, .none:
            // The MCP requests are the connection's (DrivenMCP).
            break
        }
    }

    /// A permission prompt: shown once, however often it is asked; one
    /// answered already, answered again.
    private func ask(_ request: AgentProtocol_V1_ApprovalRequest) {
        guard !request.id.isEmpty else { return }
        if let given = answered.last(where: { $0.id == request.id }) {
            deliver(.with { $0.approval = given.approval })
            return
        }
        guard asking[request.id] == nil else { return }
        asking[request.id] = request
        continuation.yield(.question(Self.prompt(request)))
    }

    private func deliver(_ message: AgentProtocol_V1_DriverMessage) {
        if let down { down.send(message) } else { held.append(message) }
    }

    /// What changed of what it is doing, as a harness's events.
    private func tell(_ state: AgentProtocol_V1_EphemeralState) {
        if state.thinking != last.thinking { continuation.yield(.thinking(state.thinking)) }
        // Compacting its context (EphemeralState.compacting_since,
        // agent_protocol 0.27.0), until it is 0 again.
        if state.compactingSince != last.compactingSince {
            continuation.yield(.compacting(since: state.compactingSince > 0 ? Double(state.compactingSince) / 1000 : nil))
        }
        // Nothing written for three minutes (EphemeralState.quiet_since,
        // agent_protocol 0.28.0), until it is 0 again.
        if state.quietSince != last.quietSince {
            continuation.yield(.quiet(since: state.quietSince > 0 ? Double(state.quietSince) / 1000 : nil))
        }
        // Words begun (EphemeralState.responding): a native harness's
        // first streamed piece, which is all the server takes of one
        // (SessionRecord.apply's `.delta`). Its words come with the row.
        // Its end is a thinking block's, a tool's call or the turn's,
        // each told of its own.
        if state.responding, !last.responding { continuation.yield(.delta(message: "", text: "")) }
        for tool in state.tools {
            // A new call, or one whose label came with its whole message
            // (begun by its name alone): the same call, its line changed.
            guard let (line, tasks) = shown(tool) else { continue }
            let told = line + (tasks.map { "\n" + $0.map { "\($0.state.rawValue) \($0.title)" }.joined(separator: "\n") } ?? "")
            guard toldTools[tool.id] != told else { continue }
            toldTools[tool.id] = told
            continuation.yield(.toolStarted(id: tool.id, name: tool.name, label: line, tasks: tasks))
        }
        let has = Set(state.tools.map(\.id))
        for id in toldTools.keys.sorted() where !has.contains(id) {
            toldTools[id] = nil
            continuation.yield(.toolFinished(id: id))
        }
        if state.activity != last.activity { continuation.yield(.activity(state.activity.isEmpty ? nil : state.activity)) }
        // A subagent sent off or ended (the wrapper's list, Codex's): the
        // session's subagents read again from its files.
        if state.subagents != last.subagents { continuation.yield(.subagents) }
        if !state.model.isEmpty, state.model != last.model { continuation.yield(.model(state.model)) }
        // A compaction whose size after Claude didn't give
        // (EphemeralState.context_compacted, agent_protocol 0.8.0): its size
        // before, until the next reply's usage; one that gave it comes as
        // context_used, below.
        if state.contextCompacted > 0, state.contextCompacted != last.contextCompacted {
            continuation.yield(.compacted(before: Int(state.contextCompacted)))
        }
        if state.contextUsed != last.contextUsed || state.contextLimit != last.contextLimit, state.contextUsed > 0 {
            continuation.yield(.context(used: Int(state.contextUsed), limit: state.contextLimit > 0 ? Int(state.contextLimit) : nil))
        }
        // What the account and the conversation have used
        // (agent_protocol 0.13.0), as the host path's harnesses say it:
        // the conversation's running total (the server counts what's
        // new), how the account is paid for, its limits.
        if state.hasSpent, !last.hasSpent || state.spent != last.spent { continuation.yield(.spent(Self.usage(state.spent))) }
        if !state.plan.isEmpty, state.plan != last.plan || state.subscription != last.subscription {
            continuation.yield(.plan(state.plan, subscription: state.subscription))
        }
        if !state.limits.isEmpty, state.limits != last.limits { continuation.yield(.limits(state.limits.map(Self.limit))) }
        // What runs in the background, whole (agent_protocol 0.13.0's
        // EphemeralState.background), as the host path's Claude says it:
        // shown, and what tells a subagent its files leave unfinished from
        // one that has ended.
        // The memory its agent and what it runs hold, as its wrapper's
        // memory guard weighs it (agent_protocol 0.14.0).
        if state.memory > 0, state.memory != last.memory { continuation.yield(.memory(Int64(clamping: state.memory))) }
        if state.background != last.background { continuation.yield(.background(state.background.map(Self.backgroundItem))) }
        // Last, so a turn's end comes after what it did. A turn the
        // wrapper says is running is one its agent has begun: the message
        // it was sent is no longer on its way (agent_protocol has no word
        // of its own for that).
        if state.busy != last.busy {
            continuation.yield(.busy(state.busy))
            if state.busy { continuation.yield(.turnBegan) }
        }
        if !state.busy { inputs = [:] }
        last = state
    }

    /// A conversation's spending, in Visor's terms.
    nonisolated static func usage(_ spent: AgentProtocol_V1_Usage) -> SessionUsage {
        SessionUsage(input: spent.input, cached: spent.cached, output: spent.output, cost: spent.hasCost ? spent.cost : nil)
    }

    /// Something running in the background, as the host path lists it
    /// (ClaudeOutput's background_tasks_changed).
    nonisolated static func backgroundItem(_ task: AgentProtocol_V1_BackgroundTask) -> StatusItem {
        StatusItem(id: task.id, kind: TurnStatus.kind(ofTask: task.type), label: task.description_p.isEmpty ? task.type : task.description_p,
                   running: true)
    }

    /// An account's limit, in Visor's terms.
    nonisolated static func limit(_ limit: AgentProtocol_V1_UsageLimit) -> UsageLimit {
        UsageLimit(name: limit.name, used: limit.hasUsed ? limit.used : nil, resets: limit.hasResets ? limit.resets : nil,
                   left: limit.hasLeft ? limit.left : nil, total: limit.hasTotal ? limit.total : nil,
                   unit: UsageLimit.Unit(rawValue: limit.unit))
    }

    /// A running call's line, as the host path shows it: for Claude, by
    /// its name until its input comes with its row, then its label from
    /// that (ClaudeToolLine); a task list's call (TodoWrite) as its list,
    /// once its input has come, and nothing before. Another harness's, its
    /// wrapper's label.
    private func shown(_ tool: AgentProtocol_V1_ToolCall) -> (line: String, tasks: [TaskItem]?)? {
        guard harness == "claude" || harness == "echo" || harness.isEmpty else { return (tool.label, nil) }
        let input = inputs[tool.id]?.input
        if ClaudeToolLine.writesTasks(tool.name) {
            guard let input, let tasks = ClaudeToolLine.tasks(name: tool.name, input: input) else { return nil }
            return (ClaudeToolLine.label(name: tool.name, input: input), tasks)
        }
        guard let input else { return (ClaudeToolLine.begun(name: tool.name), nil) }
        return (ClaudeToolLine.label(name: tool.name, input: input), nil)
    }

    /// Whether the driver logs what each wrapper sends, by kind alone
    /// (`VISOR_DRIVER_TRACE=1`): never words, labels or ids.
    nonisolated static let tracing = ProcessInfo.processInfo.environment["VISOR_DRIVER_TRACE"] == "1"

    /// A wrapper's message in a few words, for the trace: its kind, and for
    /// a state which of its flags are on and how many tools run.
    nonisolated static func kind(of message: AgentProtocol_V1_WrapperMessage) -> String {
        switch message.message {
        case .hello: return "hello"
        case .entries(let rows): return "entries (\(rows.entries.count))"
        case .state(let state):
            let flags = [state.busy ? "busy" : nil, state.thinking ? "thinking" : nil, state.responding ? "responding" : nil].compactMap { $0 }
            return "state (" + (flags + ["\(state.tools.count) tools"]).joined(separator: ", ") + ")"
        case .sessionID: return "session id"
        case .ended: return "ended"
        case .approval: return "approval"
        case .approvalWithdrawn: return "approval withdrawn"
        case .mcp: return "mcp"
        case .image(let part): return "image (\(part.data.count) bytes)"
        case .failure: return "failure"
        case .sideAnswer: return "side answer"
        case .notice: return "notice"
        case .modelRefused: return "model refused"
        case .none: return "nothing"
        }
    }

    /// A row as the wire has it, as Visor's, from a wrapper that says no
    /// more of it (older than agent_protocol 0.10.0; DrivenRows takes the
    /// rest).
    nonisolated static func row(_ entry: AgentProtocol_V1_TranscriptEntry) -> TranscriptEntry {
        let role: TranscriptEntry.Role = switch entry.role {
        case .user: .user
        case .tool: .tool
        default: .assistant
        }
        return TranscriptEntry(id: entry.id, role: role, text: entry.text, activities: entry.activities,
                               toolName: entry.toolName.isEmpty ? nil : entry.toolName)
    }
}

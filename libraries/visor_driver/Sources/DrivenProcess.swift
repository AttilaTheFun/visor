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
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }

    /// The connected wrapper's way down, and its connection's id.
    private var down: (id: UUID, send: (AgentProtocol_V1_DriverMessage) -> Void)?
    /// What waits for a wrapper to connect.
    private var held: [AgentProtocol_V1_DriverMessage] = []
    /// What the wrapper last said it was doing: each change told once.
    private var last = AgentProtocol_V1_EphemeralState()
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
    /// The harness its wrapper runs ("claude", "codex"), as its hello said.
    private(set) var harness = ""
    /// Its rows, made as the host path makes them from the harness's file
    /// (DrivenRows), and the pictures coming up for them.
    private var made = DrivenRows()

    init() {
        (events, continuation) = AsyncStream.makeStream()
    }

    // MARK: - The session's side

    func send(_ text: String) throws {
        deliver(.with { $0.send = .with { $0.id = UUID().uuidString.lowercased(); $0.text = text } })
    }

    /// Nothing to start: the wrapper runs the agent, wherever it is.
    func start() throws {}

    func interrupt() { deliver(.with { $0.interrupt = .init() }) }

    func stop() { deliver(.with { $0.stop = .init() }) }

    func end(within deadline: Duration) async { stop() }

    var takesHandBack: Bool { wrapperProtocol >= 2 }

    func handBack() {
        handingBack = true
        deliver(.with { $0.handBack = .init() })
    }

    // MARK: - The wrapper's side

    /// Whether a wrapper is connected now: its stream is live.
    var isAttached: Bool { down != nil }

    /// A wrapper connected: what it is sent from now on, and what waited.
    func attach(_ send: @escaping (AgentProtocol_V1_DriverMessage) -> Void) -> UUID {
        let id = UUID()
        down = (id, send)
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
        for prompt in asking.keys.sorted() { continuation.yield(.withdrawn(prompt)) }
        asking = [:]
        if last.busy {
            last.busy = false
            continuation.yield(.busy(false))
        }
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
        switch message.message {
        case .entries(let rows):
            let made = self.made.rows(for: rows.entries, harness: harness)
            if !made.isEmpty { continuation.yield(.rows(made)) }
        case .image(let part):
            self.made.take(part)
        case .state(let state):
            tell(state)
        case .ended(let why):
            tell(.init())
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
        // Words begun (EphemeralState.responding): a native harness's
        // first streamed piece, which is all the server takes of one
        // (SessionRecord.apply's `.delta`). Its words come with the row.
        // Its end is a thinking block's, a tool's call or the turn's,
        // each told of its own.
        if state.responding, !last.responding { continuation.yield(.delta(message: "", text: "")) }
        let had = Dictionary(last.tools.map { ($0.id, $0.label) }, uniquingKeysWith: { $1 })
        for tool in state.tools where had[tool.id] != tool.label {
            // A new call, or one whose label came with its whole message
            // (begun by its name alone): the same call, its line changed.
            continuation.yield(.toolStarted(id: tool.id, name: tool.name, label: tool.label, tasks: nil))
        }
        let has = Set(state.tools.map(\.id))
        for tool in last.tools where !has.contains(tool.id) { continuation.yield(.toolFinished(id: tool.id)) }
        if state.activity != last.activity { continuation.yield(.activity(state.activity.isEmpty ? nil : state.activity)) }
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
        // Last, so a turn's end comes after what it did. A turn the
        // wrapper says is running is one its agent has begun: the message
        // it was sent is no longer on its way (agent_protocol has no word
        // of its own for that).
        if state.busy != last.busy {
            continuation.yield(.busy(state.busy))
            if state.busy { continuation.yield(.turnBegan) }
        }
        last = state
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

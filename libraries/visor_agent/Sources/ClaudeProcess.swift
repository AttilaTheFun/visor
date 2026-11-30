// Claude Code as a session: one `claude -p` process with stream-json on
// both ends, fed a user message per turn on stdin, kept alive between
// turns. A stopped (or exited) process is resumed by its session id on the
// next turn, so the conversation is never lost.
//
// The output stream (with --include-partial-messages):
//   {"type":"system","subtype":"init","session_id":…}
//   {"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":…}}}
//   {"type":"assistant","message":{"id":…,"content":[{"type":"text"|"tool_use"|"thinking",…}]}}
//   {"type":"user","message":{"content":[{"type":"tool_result",…}]}}
//   {"type":"result","is_error":…,"result":…}

import Foundation
import VisorProtocol
import VisorSystem

@MainActor
public final class ClaudeProcess: AgentProcess, HostableProcess {
    public let events: AsyncStream<AgentEvent>
    private let emit: AsyncStream<AgentEvent>.Continuation

    private let cwd: String
    /// "claude", or another CLI speaking the same stream-json protocol.
    private let tool: String
    public var skipPermissions: Bool
    public var model: String?
    public var effort: String?
    public var approvalEnvironment: [String: String] = [:]
    /// The running agent. One that was stopped is no longer this, and what
    /// it still says is not passed on.
    private var child: (any AgentChild)?
    public private(set) var resumeID: String?
    public var resumeCommand: String? {
        guard let id = resumeID else { return nil }
        return "cd \(ClaudeProcess.quoted(cwd)) && \(tool) --resume \(id)"
    }
    /// The message a resume picks the conversation up at (`resume(at:)`).
    private var resumeAt: String?
    /// The next spawn copies the conversation it resumes, with an id of its
    /// own (`fork(at:)`), until that copy has begun.
    private var forking = false
    /// Side questions asked and not yet answered, by their request's id.
    private var sideAnswers: [String: CheckedContinuation<String, any Error>] = [:]
    private var counter = 0
    /// Set by `interrupt()`: the error result that follows is the turn
    /// ending on request, not a failure to show.
    private var interrupting = false
    /// How long a turn has to end once interrupted before its agent is
    /// ended (the conversation goes on from the next message, resumed): a
    /// claude stuck in a tool, or that never answers the interrupt, would
    /// otherwise hold the session and all that is queued for it (7 Nov 2026,
    /// eighteen messages behind a Write that never came back).
    var interruptGrace: Duration = .seconds(20)
    /// Turns ended so far: an interrupt's deadline is for its own turn.
    private var turnsEnded = 0
    /// A message is written and its turn has not begun (claude says so
    /// with its `system/init`): an interrupt now is taken and ignored —
    /// the turn then runs to its end (measured) — so it waits for the turn
    /// to begin (`stopWhenBegun`).
    private var turnStarting = false
    private var stopWhenBegun = false
    /// A turn is running: one sent, or one claude began itself (when a
    /// background task it started finishes, it carries on without a
    /// message — measured), which `system/init` says as it does any turn.
    private var working = false
    /// The id of the assistant message whose words are streaming now,
    /// from its message_start; each delta is named with it.
    private var streamingMessageID = ""
    private var streamCounter = 0
    /// The permission mode the running agent was asked to start in, until
    /// it says which it started in.
    private var askedMode: String?

    /// - Parameter resume: the session id to pick up (an unarchived session).
    public init(cwd: String, skipPermissions: Bool, resume: String? = nil, tool: String = "claude") {
        self.cwd = cwd
        self.skipPermissions = skipPermissions
        self.resumeID = resume
        self.tool = tool
        (events, emit) = AsyncStream.makeStream()
    }

    /// The mode a session's agent is started in: manual accepts edits and
    /// asks for the rest; auto-approving is Claude's auto mode on the
    /// computer itself and bypasses permissions only in a container
    /// (ClaudeManagedPolicy.autoApproveMode). Another CLI, with no auto
    /// mode, bypasses in a container and asks otherwise.
    static func permissionMode(skip: Bool, tool: String, policy: ClaudeManagedPolicy, contained: Bool) -> String {
        guard skip else { return "acceptEdits" }
        if tool == "claude" { return policy.autoApproveMode(contained: contained) }
        return contained ? "bypassPermissions" : "acceptEdits"
    }

    /// Whether the agent started in another permission mode than the one
    /// asked for.
    static func startedOtherwise(asked: String, reported: String) -> Bool { !reported.isEmpty && reported != asked }

    static func quoted(_ path: String) -> String {
        path.contains(" ") ? "'\(path)'" : path
    }

    public func send(_ text: String) throws {
        let child = try running() ?? spawn()
        child.write([
            "type": "user",
            "message": ["role": "user", "content": [["type": "text", "text": text]]],
        ])
        turnStarting = true
        working = true
        emit.yield(.busy(true))
        emit.yield(.activity("Thinking…"))
    }

    public func start() throws { _ = try running() ?? spawn() }

    /// The model a message says it ran on, if it ran on one: Claude Code
    /// marks the messages it writes itself (a goal set, an interruption)
    /// "<synthetic>", which is no model.
    static func ranModel(_ model: String?) -> String? {
        guard let model, !model.isEmpty, !model.hasPrefix("<") else { return nil }
        return model
    }

    /// A Claude model's context window, as Claude Code's own `/context`
    /// reports it: the Claude 5 family runs at a million tokens, the 3 and
    /// 4 families (Haiku 4.5 among them) at two hundred thousand.
    static func contextWindow(for model: String?) -> Int {
        guard let model else { return 1_000_000 }
        if model.contains("haiku") || model.contains("-3") || model.contains("-4") { return 200_000 }
        return 1_000_000
    }

    public var processID: Int32? { running()?.pid }

    public func resume(at message: String?) {
        // A fork not yet made keeps the point it copies the conversation
        // to: it is no branch the file went on to elsewhere.
        guard !forking else { return }
        resumeAt = message
    }

    /// Claude Code's own `--fork-session`, with `--resume-session-at` for a
    /// branch: another CLI takes neither.
    public func fork(at message: String?) -> Bool {
        guard tool == "claude" else { return false }
        forking = true
        resumeAt = message
        return true
    }

    /// Claude Code's `/btw`: a `side_question` control request, which the
    /// running agent answers beside its turn, even mid-turn, from the
    /// conversation and the earlier side questions, using no tools. An
    /// agent not running is started for it (it answers from the
    /// conversation it resumed before any turn).
    public func askSide(_ question: String, after earlier: [SideQuestion]) async throws -> String {
        guard tool == "claude" else { throw AgentProcessError.declined("\(tool) takes no side questions.") }
        let child = try running() ?? spawn()
        counter += 1
        let id = "side-\(counter)"
        let history = earlier.compactMap { item in item.answer.map { ["question": item.question, "response": $0] } }
        child.write([
            "type": "control_request",
            "request_id": id,
            "request": ["subtype": "side_question", "question": question, "history": history],
        ])
        return try await withCheckedThrowingContinuation { sideAnswers[id] = $0 }
    }

    /// The side questions waiting on an agent that is gone: none will be
    /// answered.
    private func abandonSideQuestions() {
        let waiting = sideAnswers.values
        sideAnswers = [:]
        for answer in waiting { answer.resume(throwing: AgentProcessError.declined("Claude stopped before it answered.")) }
    }

    package var hostedChild: HostedChild? { running() as? HostedChild }
    package var carried: [String: String] { [:] }

    /// An agent left running by an earlier launch: heard from here on.
    package func adopt(_ child: any AgentChild, carried: [String: String]) {
        self.child = child
        follow(child)
    }

    private func running() -> (any AgentChild)? {
        guard let child, child.isRunning else { return nil }
        return child
    }

    /// Ends the turn in flight without ending the process: a control
    /// message claude answers by aborting the turn (a result follows) and
    /// staying up, ready for the next message on the same stdin.
    public func interrupt() {
        guard let child = running() else { return }
        interrupting = true
        endIfStillWorking(child)
        if turnStarting {
            stopWhenBegun = true
            return
        }
        stopWhenBegun = false
        child.write([
            "type": "control_request",
            "request_id": "int-\(counter)",
            "request": ["subtype": "interrupt"],
        ])
        counter += 1
    }

    /// Once an interrupt's grace is over: if the turn it asked to end is
    /// still going in the same agent, the agent is ended, and with it the
    /// turn; the session is idle and what waits for it goes over.
    private func endIfStillWorking(_ child: any AgentChild) {
        let turn = turnsEnded
        let grace = interruptGrace
        Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard let self, self.child === child, self.turnsEnded == turn, self.working || self.turnStarting else { return }
            self.emit.yield(.notice("Claude didn't end the turn when asked, so its agent was stopped. The conversation goes on from the next message."))
            self.stop()
        }
    }

    /// Graceful first: end of input lets claude finish and exit on its
    /// own; anything still running after a moment is terminated.
    public func stop() {
        guard let child = release() else { return }
        Task { await child.end(grace: .seconds(2)) }
    }

    public func end(within deadline: Duration) async {
        guard let child = release() else { return }
        await child.end(grace: max(.zero, deadline - .seconds(1)))
    }

    /// Lets go of the running agent, for whoever is ending it: from here
    /// the session is idle, and the agent's exit is expected.
    private func release() -> (any AgentChild)? {
        guard let child else { return nil }
        self.child = nil
        abandonSideQuestions()
        working = false
        emit.yield(.activity(nil))
        emit.yield(.memory(nil))
        emit.yield(.busy(false))
        return child
    }

    private func spawn() throws -> any AgentChild {
        guard let executable = ToolPath.resolve(tool) else { throw AgentProcessError.toolMissing(tool) }
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages"]
        // Visor's MCP server: the other sessions, and the permission prompt
        // answered from the client. Claude Code offers its questions to the
        // user (AskUserQuestion) only where a prompt can answer them, so
        // Claude has the prompt in either mode: auto-approving, only its
        // questions come to it; manual, every tool call too. (Another CLI
        // has it only in manual mode.)
        let prompt = !skipPermissions || tool == "claude"
        // Claude Code's MCP servers inherit its environment, where Visor's
        // variables are (below); another CLI's are given theirs.
        let mcp = VisorMCP.claudeConfig(approvalEnvironment, approvals: prompt, inherits: tool == "claude")
        if let mcp { args += ["--mcp-config", mcp] }
        // Manual: edits are accepted, everything else asks the user.
        let mode = Self.permissionMode(skip: skipPermissions, tool: tool, policy: tool == "claude" ? .current : ClaudeManagedPolicy(),
                                       contained: SystemPlatform.current.host.inContainer)
        askedMode = mode
        args += ["--permission-mode", mode]
        if mcp != nil, prompt { args += ["--permission-prompt-tool", "mcp__visor__approve"] }
        if let model, !model.isEmpty { args += ["--model", model] }
        if let effort, !effort.isEmpty { args += ["--effort", effort] }
        if let resumeID {
            args += ["--resume", resumeID]
            // Claude Code's own option, which the Agent SDK's resumeSessionAt
            // passes; another CLI does not take it.
            if let resumeAt, tool == "claude" { args += ["--resume-session-at", resumeAt] }
            // A fork or a branch: the conversation copied, under an id of
            // its own, which the copy says when it begins.
            if forking { args += ["--fork-session"] }
        }
        // The agent is told which session it is, so it can name itself
        // when it asks the server to restart (VISOR_SESSION).
        let environment = ToolPath.environment().merging(approvalEnvironment) { _, ours in ours }
        let child = try AgentChildren.start(executable: executable, arguments: args, directory: HostFolders.resolve(cwd),
                                            environment: environment, session: approvalEnvironment["VISOR_SESSION"], harness: tool)
        self.child = child
        follow(child)
        return child
    }

    /// Hears the agent: everything it says, in order, and then how it ended.
    private func follow(_ child: any AgentChild) {
        interrupting = false
        turnStarting = false
        stopWhenBegun = false
        working = false
        let tool = self.tool
        // Everything it says, in order, and then how it ended.
        Task { [weak self] in
            for await output in child.output.lines({ ClaudeOutput.parse($0) }) {
                guard let self else { return }
                if self.child === child { self.take(output) }
            }
            let exit = await child.exit.value
            guard let self, self.child === child else { return }
            self.child = nil
            self.abandonSideQuestions()
            self.working = false
            self.emit.yield(.activity(nil))
            self.emit.yield(.memory(nil))
            self.emit.yield(.busy(false))
            if exit.status != 0, !exit.signaled { self.emit.yield(.failure("\(tool) exited with status \(exit.status)")) }
        }
        Task { [weak self] in
            for await line in child.errors.lines({ $0.contains("Error") || $0.contains("error") ? [$0] : [] }) {
                guard let self else { return }
                if self.child === child { self.emit.yield(.failure(line)) }
            }
        }
        Task { [weak self] in
            for await notice in child.notices {
                guard let self else { return }
                if self.child === child { self.emit.yield(.notice(notice)) }
            }
        }
        (child as? HostedChild)?.onMemory = { [weak self] bytes in
            if let self, self.child === child { self.emit.yield(.memory(Int64(clamping: bytes))) }
        }
    }

    /// A compaction's end as the session takes it: the context's size
    /// at once when Claude says it, else compacted until the next request
    /// measures it.
    static func compaction(before: Int, after: Int?) -> AgentEvent {
        if let after, after > 0 { return .context(used: after, limit: nil) }
        return .compacted(before: before)
    }

    private func take(_ output: ClaudeOutput) {
        switch output {
        case .commands(let list):
            emit.yield(.commands(list))
        case .began(let session, let model, let keySource, let mode):
            // Started in another mode than asked, auto-approving: a policy
            // kept it from approving tools itself, so the user approves
            // them (Visor never answers for them).
            if skipPermissions, let asked = askedMode, let mode, Self.startedOtherwise(asked: asked, reported: mode) {
                emit.yield(.manual("Claude started in its \u{201C}\(mode)\u{201D} mode, not \u{201C}\(asked)\u{201D}: an administrator's "
                    + "policy limits its permission modes. This session is Manual now, and asks you before each tool it runs."))
            }
            askedMode = nil
            // The turn has begun: an interrupt asked for before it is sent.
            turnStarting = false
            if stopWhenBegun { interrupt() }
            // One claude began itself: the session is working, as for one
            // sent.
            if !working {
                working = true
                emit.yield(.busy(true))
                emit.yield(.activity("Thinking…"))
            }
            // Claude has the message: what it does next is thinking.
            emit.yield(.turnBegan)
            if let session {
                // A copy that has begun is a conversation of its own: it
                // resumes by its own id from here on, from its own end.
                if forking, session != resumeID {
                    forking = false
                    resumeAt = nil
                }
                resumeID = session
                emit.yield(.session(session))
            }
            if let model = Self.ranModel(model) { emit.yield(.model(model)) }
            // A login is a subscription; a key is paid for by the token.
            if let keySource {
                let subscription = keySource == "none"
                emit.yield(.plan(subscription ? "Subscription" : "API key", subscription: subscription))
            }
        case .messageStarted(let id):
            // A new message begins: its own row from here on, never run
            // together with the one before (a tool call between two
            // messages gives no separator).
            streamCounter += 1
            streamingMessageID = id ?? "stream-\(streamCounter)"
        case .text(let text):
            emit.yield(.delta(message: streamingMessageID, text: text))
        case .blockStarted(let thinking, let tool, let words):
            // A tool's call shows from its block's start, by its name, its
            // label once its message is whole, as under agent-wrapper
            // (DrivenProcess). A task list's (TodoWrite) is its list, which
            // comes with the whole message.
            if let tool, let id = tool.id, !ClaudeToolLine.writesTasks(tool.name) {
                emit.yield(.activity(tool.label))
                emit.yield(.toolStarted(id: id, name: tool.name, label: tool.label, tasks: nil))
                return
            }
            if thinking { emit.yield(.activity("Thinking…")) }
            emit.yield(.thinking(thinking))
            // Words begun: responding from here, as under agent-wrapper
            // (EphemeralState.responding), not from their first piece.
            if words { emit.yield(.delta(message: streamingMessageID, text: "")) }
        case .assistant(let model, let tokens, let tools):
            if let model = Self.ranModel(model) { emit.yield(.model(model)) }
            if tokens > 0 { emit.yield(.context(used: tokens, limit: Self.contextWindow(for: model))) }
            for tool in tools {
                emit.yield(.activity(tool.label))
                counter += 1
                emit.yield(.toolStarted(id: tool.id ?? "tool-\(counter)", name: tool.name, label: tool.label, tasks: tool.tasks))
            }
        case .toolResults(let ids):
            for id in ids { emit.yield(.toolFinished(id: id)) }
            emit.yield(.activity("Thinking…"))
            emit.yield(.thinking(true))
        case .limits(let limits):
            emit.yield(.limits(limits))
        case .background(let items):
            emit.yield(.background(items))
        case .subagentWork:
            emit.yield(.subagents)
        case .compacted(let before, let after):
            emit.yield(Self.compaction(before: before, after: after))
        case .controlResponse(let id, let answer, let error):
            guard let waiting = sideAnswers.removeValue(forKey: id) else { return }
            if let answer {
                waiting.resume(returning: answer)
            } else {
                waiting.resume(throwing: AgentProcessError.declined(error ?? "Claude had no answer."))
            }
        case .result(let failure, let spent):
            turnsEnded += 1
            turnStarting = false
            stopWhenBegun = false
            working = false
            if let spent { emit.yield(.spent(spent)) }
            // An interrupt ends the turn with an error result of its own
            // (error_during_execution); that is the stop the user asked
            // for, not something to show as a failure.
            let wasInterrupt = interrupting
            interrupting = false
            if !wasInterrupt, let failure { emit.yield(.failure(failure)) }
            emit.yield(.activity(nil))
            emit.yield(.busy(false))
        }
    }
}

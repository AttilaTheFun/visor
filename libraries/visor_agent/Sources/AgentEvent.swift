import Foundation
import Synchronization
import VisorProtocol

public enum AgentEvent: Sendable {
    /// More of the reply being written: words streamed for the assistant
    /// message with this id. The server takes them only as a sign that
    /// the agent is responding (TurnState); the words come with the
    /// message's row.
    case delta(message: String, text: String)
    /// The agent has the message it was sent, and its turn has begun (or
    /// one it began itself has): no longer sending.
    case turnBegan
    /// What the agent is doing now, or nothing (one line, for a list).
    case activity(String?)
    /// The model is thinking, or has stopped.
    case thinking(Bool)
    /// A tool call began: what it is, for the turn's status; for a task
    /// list tool, the list as written.
    case toolStarted(id: String, name: String, label: String, tasks: [TaskItem]?)
    /// The tool with this id finished.
    case toolFinished(id: String)
    case busy(Bool)
    /// The agent ended with these messages, as they were sent to it, never
    /// begun (oldest first): the next agent's to have.
    case neverBegun([String])
    /// A failure to show under the transcript.
    case failure(String)
    /// The tokens the last request carried, and the model's window: how
    /// full the agent's context is.
    case context(used: Int, limit: Int?)
    /// The agent compacted its context, from this many tokens (0: it
    /// didn't say), without saying its size now (one that says is
    /// `.context`): the last reading is gone, and the next request's is
    /// the context's size.
    case compacted(before: Int)
    /// The agent has been compacting its context since then (seconds since
    /// 1970), or no longer is: done, failed or interrupted. It says nothing
    /// else meanwhile, for a minute or more.
    case compacting(since: Double?)
    /// The agent has written nothing since then (seconds since 1970), long
    /// enough to say so; nil once it writes again.
    case quiet(since: Double?)
    /// The agent's own session id, once it has one: where its transcript
    /// file is.
    case session(String)
    /// The slash commands the agent takes, as it lists them.
    case commands([SlashCommand])
    /// The model the agent says it is actually running.
    case model(String)
    /// The model asked for that the agent didn't take, and why: it runs on
    /// as it was.
    case modelRefused(String, reason: String)
    /// What the agent's session has used, as the agent's own running
    /// total: which may start over when the agent is launched again.
    case spent(SessionUsage)
    /// How the agent's account is paid for: the plan, in words.
    case plan(String, subscription: Bool)
    /// The account's windows and budgets as they stand.
    case limits([UsageLimit])
    /// What the agent has running in the background, whole, whenever it
    /// changes; empty when it waits on nothing.
    case background([StatusItem])
    /// Rows of the conversation, new or changed, from an agent whose rows
    /// don't come from a file here: one run under agent_protocol's wrapper,
    /// whose driver this server is (a row again by its id replaces it).
    case rows([TranscriptEntry])
    /// A subagent did something: the session's subagents may have changed.
    case subagents
    /// The goal the agent itself says it works toward (Codex's), or none:
    /// met (`met`), or cleared.
    case goal(String?, met: Bool)
    /// The agent started in another permission mode than the one asked
    /// for (an administrator's policy kept it from auto-approving): the
    /// session is manual from here, and says why.
    case manual(String)
    /// Something to tell the user about the session, in words: the answer
    /// to a command that has no row of its own.
    case notice(String)
    /// How much memory the agent and what it runs are using, as its host
    /// says (nil once it has gone).
    case memory(Int64?)
    /// The agent asks the user something and waits (Codex's
    /// request_user_input): shown as the session's pending approval, with
    /// its questions; the answers go back through `AgentProcess.answer`.
    case question(ApprovalRequest)
    /// The agent no longer waits on the question or approval with this id
    /// (it gave up on it, or it was answered elsewhere): no longer shown.
    case withdrawn(String)
}

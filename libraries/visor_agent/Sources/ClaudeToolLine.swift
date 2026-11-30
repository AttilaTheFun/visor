// A Claude Code tool call's line in a turn's status, the same whichever
// path tells it: the host's (ClaudeOutput, from Claude's own output) and
// agent-wrapper's (DrivenProcess, from its wrapper's state and rows). A
// call shows from its block's start by its name alone, then by its label
// once its input has come with the whole message.

import Foundation
import VisorProtocol
import VisorSystem

package enum ClaudeToolLine {
    /// A call's line before its input has come: its name, a passed-on MCP
    /// server's tool by its server and its own name ("nimbus: exec").
    package static func begun(name: String) -> String {
        if name.hasPrefix("mcp__visor__"), let shown = VisorMCP.shownName(name) { return shown }
        return name
    }

    /// A call's line once its input has come (ClaudeOutput.label).
    package static func label(name: String, input: [String: Any]) -> String {
        ClaudeOutput.label(name: name, input: input)
    }

    /// Whether the tool writes the task list (TodoWrite): its call is the
    /// list, never a tool waited on.
    package static func writesTasks(_ name: String) -> Bool { name == "TodoWrite" }

    /// The task list a call writes, from its input.
    package static func tasks(name: String, input: [String: Any]) -> [TaskItem]? {
        TurnStatus.tasks(named: name, input: input)
    }
}

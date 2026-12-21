// Visor's MCP server as a session's rows show its tools: the servers the
// computer passes on to a session (MCPProxy) are listed among Visor's own
// as `<server>__<tool>`, and a call of one shows by its server and its
// own name.

import Foundation

enum VisorMCP {
    /// A proxied tool (MCPProxy's) as a session's row shows a call of it:
    /// "gh: pr_create" for Claude's `mcp__visor__gh__pr_create` or Codex's
    /// `gh__pr_create`; nil for any other tool.
    static func shownName(_ tool: String) -> String? {
        let name = tool.hasPrefix("mcp__visor__") ? String(tool.dropFirst("mcp__visor__".count)) : tool
        guard let split = name.range(of: "__"), split.lowerBound > name.startIndex else { return nil }
        return name[..<split.lowerBound] + ": " + name[split.upperBound...]
    }
}

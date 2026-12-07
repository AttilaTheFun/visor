import VisorProtocol

/// Where the MCP server's messages to the agent go: back through its
/// wrapper (DrivenMCPOutput); a test's own.
package protocol MCPOutput: Sendable {
    func send(_ message: JSONValue)
}

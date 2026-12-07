import Foundation
import VisorMCPBridge

// `visor-agent-host mcp-headers`: the headers a Sessions container agent's
// Claude shows agent-proxy's MCP pass-through (its headersHelper). The
// program's name is from when it was each agent's host; it has no other
// command now.
if CommandLine.arguments.dropFirst().first == "mcp-headers" {
    exit(MCPHeadersMain.run(ProcessInfo.processInfo.environment))
}
if CommandLine.arguments.dropFirst().first == "--version" {
    print("visor-agent-host")
    exit(0)
}
FileHandle.standardError.write(Data("usage: visor-agent-host mcp-headers\n".utf8))
exit(64)

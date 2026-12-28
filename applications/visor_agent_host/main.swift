import Foundation
import VisorMCPBridge

// visor-agent-host, in Visor's bundle: its commands are AgentHostCommand's,
// as they are in the containers, where visor-server is run by its name.
exit(AgentHostCommand.run(Array(CommandLine.arguments.dropFirst()), environment: ProcessInfo.processInfo.environment))

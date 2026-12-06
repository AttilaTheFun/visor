// visor-server on a Mac, headless: the command-line server with the
// Mac's system, for a server a script or a sandbox starts (no menu bar
// app; `visor-server help` for its commands and options). Its driver is on
// by default, as Visor.app's and the Linux server's are
// (VisorDriver+Environment: 7434, or the next free port beside Visor.app;
// VISOR_AGENT_PROTOCOL_PORT=0 for none), so its native sessions' agents
// run under agent-wrapper.

import Foundation
import VisorDriver
import VisorServer
import VisorServerCLI
import VisorServerMac

let agentProtocol = VisorDriver.Listening.fromEnvironment(ProcessInfo.processInfo.environment, log: { VisorServer.log($0) })
let status = await ServerCommand(system: MacSystem(), beforeServer: { agentProtocol?.listen() },
                                 onServer: { server in agentProtocol?.serve(server) }).main()
exit(status)

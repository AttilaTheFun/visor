// A command-line server's driver (agent_protocol's AgentDriver and the
// dispatcher), from its environment: on by default, as Visor.app's is, so
// its native sessions' agents run under agent-wrapper (dial-in) wherever
// the server runs, never the old host path.
//
// - VISOR_AGENT_PROTOCOL_PORT: the port; `0` (or anything not a port): no
//   driver. Unset: 7434, Visor.app's, if it's free on loopback, else the next
//   free one up to 7533 (a command-line server beside Visor.app takes
//   another: its native wrappers are told its own URL).
// - VISOR_AGENT_PROTOCOL_HOST (127.0.0.1), VISOR_AGENT_PROTOCOL_URL
//   (http://<host>:<port>), VISOR_AGENT_PROTOCOL_CONTAINER_URL (none), and
//   VISOR_JOB_HARNESS (claude; echo for a test without a model), as before.

import CAgentProxyPOSIX
import Foundation

extension VisorDriver.Listening {
    /// The driver's default port, Visor.app's.
    public static let defaultPort = 7434
    /// How far past it a command-line server looks for a free one.
    static let portsTried = 100

    /// The driver `environment` asks for (on unless its port is `0`); nil
    /// for none, or no free port.
    /// `socket`: the driver's socket file too (the system's place unless
    /// given; nil for none).
    public static func fromEnvironment(_ environment: [String: String], isFree: (Int) -> Bool = LoopbackPorts.isFree,
                                       socket: @autoclosure () -> String? = VisorDriver.Listening.defaultSocket,
                                       log: (String) -> Void = { _ in }) -> VisorDriver.Listening? {
        let port: Int
        if let given = environment["VISOR_AGENT_PROTOCOL_PORT"] {
            guard let number = Int(given.trimmingCharacters(in: .whitespaces)), (1...65535).contains(number) else {
                log("driver: off (VISOR_AGENT_PROTOCOL_PORT=\(given)): native sessions' agents can't dial in")
                return nil
            }
            port = number
        } else {
            guard let free = (defaultPort..<(defaultPort + portsTried)).first(where: isFree) else {
                log("driver: no loopback port free from \(defaultPort) to \(defaultPort + portsTried - 1): native sessions' agents can't dial in")
                return nil
            }
            port = free
        }
        let host = environment["VISOR_AGENT_PROTOCOL_HOST"] ?? "127.0.0.1"
        return VisorDriver.Listening(host: host, port: port, url: environment["VISOR_AGENT_PROTOCOL_URL"] ?? "http://\(host):\(port)",
                                     containerURL: environment["VISOR_AGENT_PROTOCOL_CONTAINER_URL"],
                                     harness: environment["VISOR_JOB_HARNESS"] ?? "claude", socket: socket())
    }
}

/// Whether a loopback port is free now (nothing answers, and it can be
/// listened on).
public enum LoopbackPorts {
    public static func isFree(_ port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
        let answered = agent_proxy_connect_tcp("127.0.0.1", UInt16(port))
        if answered >= 0 {
            close(answered)
            return false
        }
        let listener = agent_proxy_listen(UInt16(port), 0)
        guard listener >= 0 else { return false }
        close(listener)
        return true
    }
}

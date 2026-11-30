// The process of a session kept under an agent Visor no longer offers
// (AgentKind.unavailable, OpenRouter's among them): the session still
// opens, with what it said, but nothing is started for it, and a message
// to it says why.

import Foundation
import VisorAgent
import VisorProtocol

@MainActor
final class UnavailableAgentProcess: AgentProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = false
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    /// The agent's own id for the conversation, kept as it was stored.
    let resumeID: String?
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }

    init(resumeID: String?) {
        self.resumeID = resumeID
        (events, _) = AsyncStream.makeStream()
    }

    func send(_ text: String) throws { throw Unavailable() }

    func start() throws { throw Unavailable() }

    func interrupt() {}

    func stop() {}

    func end(within deadline: Duration) async {}

    /// Why nothing was sent or started.
    struct Unavailable: LocalizedError {
        var errorDescription: String? {
            "This session's agent is no longer available in Visor, so it can't be started. Its transcript is kept."
        }
    }
}

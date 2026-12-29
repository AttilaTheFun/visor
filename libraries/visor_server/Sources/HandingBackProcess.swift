// A driven session's process that can hand its session back (agent_protocol's
// DriverMessage.hand_back): its wrapper said protocol 2 or more in its hello,
// so, asked to, it ends its agent as a stop does and then returns the
// conversation (AgentDriver.ReturnConversation) instead of leaving it where
// it ran. VisorDriver's DrivenProcess; moveBack asks it (VisorServer+HandBack).

import VisorAgent
import VisorProtocol

@MainActor
package protocol HandingBackProcess: AgentProcess {
    /// Whether its wrapper takes a hand-back: its latest hello said
    /// protocol 2 or more.
    var takesHandBack: Bool { get }
    /// Its agent ended and its conversation returned: `hand_back` down to its
    /// wrapper, or held for the wrapper's next connection.
    func handBack()
    /// Whether its wrapper takes a model change live: its latest hello said
    /// protocol 3 or more (agent_protocol 0.12.0).
    var takesModelLive: Bool { get }
    /// The model and effort for its turns from now, down to its wrapper
    /// (DriverMessage.model), or held for its next connection: the harness
    /// that runs takes them, with no restart (Claude's effort aside, a
    /// launch option).
    func changeModel(_ model: String?, effort: String?)
    /// A new memory limit for its agent and what it runs (0: none), down to
    /// its wrapper (DriverMessage.memory_limit) when its hello said protocol
    /// 5 or more; an older wrapper keeps the one it started with.
    func setMemoryLimit(_ bytes: UInt64)
    /// Whether a wrapper is connected and has said what it is doing since
    /// it connected: until then whether its agent is mid-turn isn't known
    /// (VisorServer+WrapperUpdate waits for it).
    var stateTold: Bool { get }
    /// When its connected wrapper last said its turn is idle: nil until it
    /// has. A message handed over after it may not have begun a turn yet.
    var idleSaidAt: ContinuousClock.Instant? { get }
    /// When its connected wrapper last said a turn is running: nil until it
    /// has. An idle report after a message went over, with no turn said
    /// since, may be one the wrapper made before it had the message.
    var turnSaidAt: ContinuousClock.Instant? { get }
    /// Whether its wrapper was last heard in the middle of a turn, though
    /// its connection or its agent may have ended since: the session then no
    /// longer counts as working, but its turn never finished.
    var heardWorking: Bool { get }
    /// Why its agent ended in the middle of a turn, as its wrapper said; nil
    /// when it said nothing of it.
    var cutOffWhy: String? { get }
    /// What its connected wrapper last said its agent has in the background;
    /// nil until it has said. The session hears of it a moment later.
    var backgroundSaid: [StatusItem]? { get }
    /// What its agent had in the background as its wrapper said it ended;
    /// nil when it said nothing of that.
    var backgroundAtItsEnd: [StatusItem]? { get }
    /// Whether nothing more is to come of its agent: its wrapper said it
    /// ended, or isn't connected.
    var heardOut: Bool { get }
    /// Whether its agent has come to the end of a turn since it started.
    var finishedATurn: Bool { get }
    /// What was sent and is held for the wrapper's next connection, oldest
    /// first, taken back: no wrapper ever had it, so another agent can.
    func takeBackHeld() -> [String]
}

extension HandingBackProcess {
    /// Told, for a process that doesn't say: its turn state is as the
    /// session has it.
    package var stateTold: Bool { true }
    /// Never said, for a process that doesn't say.
    package var idleSaidAt: ContinuousClock.Instant? { nil }
    /// Never said, for a process that doesn't say.
    package var turnSaidAt: ContinuousClock.Instant? { nil }
    /// Never, for a process that doesn't say.
    package var heardWorking: Bool { false }
    /// Never said, for a process that doesn't say.
    package var cutOffWhy: String? { nil }
    /// Never said, for a process that doesn't say.
    package var backgroundAtItsEnd: [StatusItem]? { nil }
    /// Never said, for a process that doesn't say.
    package var backgroundSaid: [StatusItem]? { nil }
    /// Always, for a process that doesn't say.
    package var heardOut: Bool { true }
    /// Not known to have, for a process that doesn't say.
    package var finishedATurn: Bool { false }
    /// Nothing, for a process that doesn't say.
    package func takeBackHeld() -> [String] { [] }
}

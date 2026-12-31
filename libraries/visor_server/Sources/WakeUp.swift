// A session's wake-up (`wake_me`, Visor's MCP): words the server gives the
// session as a turn of its own when it's due, so an agent waiting on
// something slow (CI, a release run) ends its turn and is woken to look
// again, rather than waiting inside one long turn while what's said to it
// queues. Once, or every so often (at least `minimumEvery` apart) a number
// of times, or until it's cancelled. Never an interruption: a turn under way runs to its end, and the
// wake-up goes over then, with whatever else waits, as one turn.

import Foundation

struct WakeUp: Codable, Equatable, Sendable {
    /// Its id, for `cancel` (`w-` and 6 hex digits).
    var id: String
    /// What the session is told.
    var text: String
    /// When it's next due.
    var due: Date
    /// How long after, again, for a repeating one.
    var every: TimeInterval?
    /// How many more times it goes over, this one included (a repeating
    /// one's; nil once, and for one that repeats until it's cancelled).
    var remaining: Int?

    /// The least time between a repeating one's turns.
    static let minimumEvery: TimeInterval = 5 * 60
    /// The soonest and the latest a wake-up may be set for.
    static let soonest: TimeInterval = 30
    static let latest: TimeInterval = 7 * 24 * 3600
    /// The most turns a repeating one gives, and its default.
    static let mostTimes = 100
    static let defaultTimes = 12
    /// The most a session may have pending.
    static let mostPending = 10

    static func newID() -> String { "w-" + String(UUID().uuidString.lowercased().prefix(6)) }

    /// Whether it repeats with no last time: until it's cancelled. (A build
    /// from before these takes one for its last turn, and drops it then.)
    var endless: Bool { every != nil && remaining == nil }

    /// Whether `turn`, a turn of this kind that waits, tells of it.
    func isTold(in turn: String) -> Bool { turn.contains("Wake-up \(id) (set with wake_me)") }

    /// What the session is told when `wakeUps` are due together: one turn.
    static func turn(_ wakeUps: [WakeUp]) -> String {
        wakeUps.map { "Wake-up \($0.id) (set with wake_me): \($0.text)" }.joined(separator: "\n\n")
    }

    /// How it stands, a line.
    func line(now: Date) -> String {
        let seconds = max(0, Int(due.timeIntervalSince(now)))
        var said = "\(id): in \(seconds) s"
        if let every, let remaining { said += ", then every \(Int(every)) s, \(remaining) time\(remaining == 1 ? "" : "s") in all" }
        if let every, endless { said += ", then every \(Int(every)) s until cancelled" }
        return said + ": \(text)"
    }
}

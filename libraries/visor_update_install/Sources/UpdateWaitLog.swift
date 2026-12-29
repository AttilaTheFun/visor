import Foundation

/// The server log's words for an update's wait for sessions to finish their
/// turns and what they run in the background: one line as it begins (how many, and by when it installs whatever
/// they do), one as it ends (why, after how long), or one when there was
/// nothing to wait for. Counts, never the sessions' names.
public struct UpdateWaitLog: Sendable {
    private let version: String
    private let since: Date
    private let until: Date
    private var waited = false

    public init(version: String, since: Date, until: Date) {
        self.version = version
        self.since = since
        self.until = until
    }

    /// Still waiting, for this many sessions mid-turn and this many with
    /// work in the background: the line that says it began, the first time;
    /// nil after.
    public mutating func waiting(for turns: Int, background: Int = 0) -> String? {
        guard !waited else { return nil }
        waited = true
        return "update \(version): waits for \(Self.count(turns, background)) to finish, and installs by \(until.formatted(.iso8601)) at the latest"
    }

    /// Called off at `now` by the person.
    public func calledOff(at now: Date) -> String { "update \(version): called off after waiting \(minutes(now)): nothing was installed" }

    /// The wait is over at `now`, with this many sessions still mid-turn and
    /// this many with work in the background (none, unless its time ran out).
    public func ended(at now: Date, stillWorking turns: Int, background: Int = 0) -> String {
        guard turns + background == 0 else {
            return "update \(version): installs after waiting \(minutes(now)), its longest, and cuts short \(Self.count(turns, background)), "
                + "told to carry on when the server is back"
        }
        return waited ? "update \(version): installs after waiting \(minutes(now)): no turn is in its way any more"
            : "update \(version): installs at once: no turn is in its way"
    }

    private func minutes(_ now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(since).rounded())
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
    }

    private static func count(_ turns: Int, _ background: Int) -> String {
        [turns == 0 ? nil : turns == 1 ? "1 session's turn" : "\(turns) sessions' turns",
         background == 0 ? nil : background == 1 ? "1 session's background work" : "\(background) sessions' background work"]
            .compactMap { $0 }.joined(separator: " and ")
    }
}

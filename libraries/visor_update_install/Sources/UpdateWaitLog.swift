import Foundation

/// The server log's words for an update's wait for sessions to finish their
/// turns: one line as it begins (how many, and by when it installs whatever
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

    /// Still waiting, for this many sessions: the line that says it began,
    /// the first time; nil after.
    public mutating func waiting(for sessions: Int) -> String? {
        guard !waited else { return nil }
        waited = true
        return "update \(version): waits for \(Self.count(sessions)) to finish, and installs by \(until.formatted(.iso8601)) at the latest"
    }

    /// The wait is over at `now`, with this many sessions still mid-turn
    /// (none, unless its time ran out).
    public func ended(at now: Date, stillWorking sessions: Int) -> String {
        guard sessions == 0 else {
            return "update \(version): installs after waiting \(minutes(now)), its longest, and cuts short \(Self.count(sessions)), "
                + "told to carry on when the server is back"
        }
        return waited ? "update \(version): installs after waiting \(minutes(now)): no turn is in its way any more"
            : "update \(version): installs at once: no turn is in its way"
    }

    private func minutes(_ now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(since).rounded())
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
    }

    private static func count(_ sessions: Int) -> String {
        sessions == 1 ? "1 session's turn" : "\(sessions) sessions' turns"
    }
}

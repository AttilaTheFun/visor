import Foundation

/// The relaunch into a checked build (`/api/restart {path}`), asked again
/// while the server refuses it only because an earlier relaunch is still
/// being watched (409: RelaunchWatchLock, a Restart Server's or another
/// update's), until that watch has ended: such a refusal is no failure of
/// the update. Anything else the server says is.
public enum UpdateRelaunch {
    /// How one ask of the server went.
    public enum Attempt: Sendable, Equatable {
        /// It took it: the app relaunches into the build.
        case started
        /// Refused while an earlier relaunch is watched (its words).
        case watched(String)
        /// Refused or unanswered for any other reason (why).
        case failed(String)
    }

    /// How long a watch lasts at most (the server's RelaunchWatchLock:
    /// the first answer's wait and the stay-up watch), with a margin: past
    /// it, a refusal still saying "watched" is a failure.
    public static let longestWait: Duration = .seconds(600 + 120 + 120)
    /// How often it asks again while watched.
    public static let retryEvery: Duration = .seconds(30)

    /// `attempt` asked until it starts the relaunch, or fails otherwise, or
    /// has been refused as watched for longer than `longestWait`; between
    /// asks, `pause` (a sleep, or a test's) for `retryEvery`. Why it didn't
    /// start, or nil once it did. On the caller's actor (the app's main
    /// actor), as `attempt` is.
    public static func run(isolation: isolated (any Actor)? = #isolation, attempt: () async -> Attempt,
                           pause: (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                           retryEvery: Duration = retryEvery, longestWait: Duration = longestWait) async -> String? {
        var waited: Duration = .zero
        while true {
            switch await attempt() {
            case .started:
                return nil
            case .failed(let why):
                return why
            case .watched(let why):
                guard waited < longestWait else {
                    return "An earlier relaunch was still being watched after \(Int(waited.components.seconds)) s: \(why)"
                }
                await pause(retryEvery)
                waited += retryEvery
            }
        }
    }
}

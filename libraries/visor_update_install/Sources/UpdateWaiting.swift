import Foundation

/// An update waiting for sessions, as the menu bar and Settings say it: which
/// version, until when, and for whom, by title.
public struct UpdateWaiting: Equatable, Sendable {
    public var version: String
    public var until: Date
    /// Mid-turn.
    public var turns: [String]
    /// Between turns, with something running in the background.
    public var background: [String]

    public init(version: String, until: Date, turns: [String], background: [String]) {
        self.version = version
        self.until = until
        self.turns = turns
        self.background = background
    }

    /// "Update 0.80.1 waits for 3 sessions to finish their turns (Manager,
    /// …) and for what 1 session runs in the background (Upstream), and
    /// installs by 21:40 at the latest."
    public func words(time: (Date) -> String) -> String {
        let one = turns.count == 1
        let parts = [
            turns.isEmpty ? nil : "for \(one ? "1 session" : "\(turns.count) sessions") to finish \(one ? "its turn" : "their turns") (\(Self.names(turns)))",
            background.isEmpty ? nil : "for what \(background.count == 1 ? "1 session runs" : "\(background.count) sessions run") in the background "
                + "(\(Self.names(background)))",
        ].compactMap { $0 }
        return "Update \(version) waits \(parts.joined(separator: " and ")), and installs by \(time(until)) at the latest."
    }

    private static func names(_ titles: [String]) -> String { titles.prefix(3).joined(separator: ", ") + (titles.count > 3 ? ", …" : "") }
}

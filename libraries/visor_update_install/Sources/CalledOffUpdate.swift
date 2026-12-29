import Foundation

/// An update the person called off while it waited, kept so it doesn't come
/// back by itself: the app it comes from offers a build that wasn't
/// installed once more on its own, as a new offer. A person's Install asks
/// again with the offer there was, so that one is taken.
public struct CalledOffUpdate: Codable, Equatable, Sendable {
    public var version: String
    public var build: String?
    public var offeredAt: Date

    public init(version: String, build: String?, offeredAt: Date) {
        self.version = version
        self.build = build
        self.offeredAt = offeredAt
    }

    /// Whether `offer` is that update come back by itself. (Half a second:
    /// the time may have been rounded where it's kept.)
    public func isRepeated(by offer: CalledOffUpdate) -> Bool {
        offer.version == version && offer.build == build && offer.offeredAt.timeIntervalSince(offeredAt) > 0.5
    }
}

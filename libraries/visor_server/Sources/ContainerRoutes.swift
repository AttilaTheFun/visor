import Foundation
import VisorProtocol

/// The ways the Sessions container's agents can be started besides as
/// themselves, as asked there while it ran.
struct ContainerRoutes: Equatable {
    /// By agent, with the models each has that way.
    var catalogs: [AgentKind: [AgentRouteCatalog]]
    /// Since when the container asked was running: started again, it may
    /// have another image.
    var since: Double?
    /// The image it ran, and when its Codex was asked for its models:
    /// `ori codex` tries a small model request as it starts, which the key
    /// pays for, so the answer stands for this image for `codexStands`.
    var image: String?
    var askedCodex: Date?

    static let codexStands: TimeInterval = 7 * 24 * 60 * 60
}

import Foundation
import VisorAgent
import VisorProtocol

/// The ways the Sessions container's agents can be started besides as
/// themselves, as asked there while it ran.
struct ContainerRoutes: Equatable {
    /// By agent, with the models each has that way: as offered, each with
    /// its maker and price (OpenRouterModels).
    var catalogs: [AgentKind: [AgentRouteCatalog]]
    /// The same as the agents answered, to be dressed again.
    var answers: [AgentKind: [AgentRouteCatalog]]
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

/// OpenRouter's public list of models, as last had: every one, and as it is
/// for the Sessions container's agents (OpenRouterModels.keepingNothing).
struct OpenRouterLists: Equatable, Sendable {
    var every: OpenRouterModels
    var contained: OpenRouterModels
}

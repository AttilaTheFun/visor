import VisorProtocol

/// The ways the Sessions container's agents can be started besides as
/// themselves, as asked there while it ran.
struct ContainerRoutes: Equatable {
    /// By agent, with the models each has that way.
    var catalogs: [AgentKind: [AgentRouteCatalog]]
    /// Since when the container asked was running: started again, it may
    /// have another image.
    var since: Double?
}

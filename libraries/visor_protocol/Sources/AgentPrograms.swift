/// The versions of an agent's program a container has.
public struct AgentPrograms: Equatable, Sendable {
    /// The image's own; nil where it didn't say.
    public var image: String?
    /// Those Visor fetched, the newest first.
    public var fetched: [String]
    /// The one of them an agent started now runs; nil, the image's.
    public var chosen: String?

    public init(image: String?, fetched: [String], chosen: String?) {
        self.image = image
        self.fetched = fetched
        self.chosen = chosen
    }
}

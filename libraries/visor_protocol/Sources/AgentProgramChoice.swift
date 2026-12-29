/// Which version of an agent's program a container's agents run, where a
/// person has chosen: one Visor fetched, or the image's own.
public struct AgentProgramChoice: Codable, Equatable, Sendable {
    /// The version chosen; nil, the image's.
    public var version: String?
    /// The one chosen before it, to go back to; nil, the image's.
    public var previous: String?
    /// Gone back to on purpose: kept to even where the image's is newer.
    public var kept: Bool

    public init(version: String? = nil, previous: String? = nil, kept: Bool = false) {
        self.version = version
        self.previous = previous
        self.kept = kept
    }
}

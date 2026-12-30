// What the server's settings say of the Sessions container, resolved for
// this Mac (ContainerSettings and agent-proxy's relay port): read by the
// engine each time it needs them, so a change takes effect at its next
// start (and turning it off stops it).

import VisorProtocol

public struct ContainerEngineConfiguration: Equatable, Sendable {
    public var enabled: Bool
    public var cpus: Int
    public var memoryGiB: Int
    /// Its disk's size (ContainerSettings.diskGiB): another than the kept
    /// disk's starts it on a new, empty one.
    public var diskGiB = Int(ContainerPins.templateGiB)
    /// Whether programs made for Intel are to run in it (Rosetta), where
    /// this Mac has it.
    public var rosetta = false
    public var idleMinutes: Int
    /// The agent image: the release's or Settings'; nil when neither pins one.
    public var image: ImageDigest?
    /// The repository it's pulled from: Visor's, or Settings'.
    public var imageRepository = ContainerPins.imageRepository
    /// Whether a person chose the image (Settings'), rather than a release:
    /// a disk it takes the place of, or leaves, is set aside, not deleted.
    public var imageChosen = false
    /// agent-proxy's relay listener on loopback: the container's way out.
    public var relayPort: Int?
    /// The checkouts' folder as the guest sees it (and agents are told it);
    /// nil: none.
    public var checkouts: String?
    /// The same folder on the host: `checkouts` itself unless set (the
    /// Visor volume's `Sources/`, shared at /Volumes/Sources).
    public var checkoutsOnHost: String?
    /// The checkouts' folder, host and guest; nil: none.
    public var checkoutsShare: SharedFolder? { checkouts.map { SharedFolder(host: checkoutsOnHost ?? $0, guest: $0) } }
    /// agent-proxy's MCP pass-through's servers, for its Claude (written at
    /// each boot); nil: its Claude's file isn't touched.
    public var claudeMCP: ContainerClaudeMCP?
    /// Its Claude's CLAUDE.md, made at a boot when there's none; nil: never.
    public var claudeInstructions: ContainerClaudeInstructions?
    /// Claude Code's managed settings and CLAUDE.md, written afresh at each
    /// boot and shared read-only (the admin container's); nil: none.
    public var managedClaude: ContainerManagedClaude?
    /// This computer's own lines for Bazel in it (ContainerSettings.bazelrc).
    public var bazelrc: String?
    /// The boxes its agents may make; nil: none.
    public var boxes: ContainerBoxes?
    /// The agents' programs a person chose a version of; none, the image's.
    public var agentPrograms: [AgentPackage: AgentProgramChoice] = [:]
    /// Read-only disks a person added: disk image files on this Mac, each
    /// attached read-only at a whole path in the container. Empty: none.
    public var readOnlyDisks: [ContainerReadOnlyDisk] = []

    public init(enabled: Bool, cpus: Int, memoryGiB: Int, idleMinutes: Int, image: ImageDigest?, relayPort: Int?, checkouts: String? = nil,
                claudeMCP: ContainerClaudeMCP? = nil, claudeInstructions: ContainerClaudeInstructions? = nil) {
        self.enabled = enabled
        self.cpus = cpus
        self.memoryGiB = memoryGiB
        self.idleMinutes = idleMinutes
        self.image = image
        self.relayPort = relayPort
        self.checkouts = checkouts
        self.claudeMCP = claudeMCP
        self.claudeInstructions = claudeInstructions
    }
}

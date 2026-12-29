// Whether this Mac has Rosetta for Linux, which runs programs made for
// Intel in the container (docs/containers.md, "Programs made for Intel").
// VisorContainer's `RosettaAvailability.current` reads this Mac's.

public enum RosettaAvailability: Equatable, Sendable {
    case installed
    /// This Mac could have it: a person installs it, from Settings.
    case notInstalled
    case notSupported

    /// Why a container that was to have it starts without; nil when it has it.
    public var missing: String? {
        switch self {
        case .installed: nil
        case .notInstalled: "it runs without Rosetta, which isn't installed on this Mac: programs made for Intel can't run in it. "
            + "Install Rosetta in Settings, then Restart."
        case .notSupported: "it runs without Rosetta, which this Mac can't have: programs made for Intel can't run in it."
        }
    }
}

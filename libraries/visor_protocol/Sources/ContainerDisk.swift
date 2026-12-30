// How a container's disk stands (docs/containers.md, "Its disk, whole"), as
// its own header has it: whether it was unmounted before its last start, and
// the errors Linux has counted on it. Visor never repairs one: a person
// replaces it, in Settings.

public struct ContainerDisk: Equatable, Sendable {
    /// Whether it has a journal, which puts it in order after a power cut.
    public var journal: Bool
    /// The errors Linux has counted on it, over all its mounts.
    public var errors: Int
    /// When the first was, in seconds since 1970.
    public var firstError: Double?
    /// Whether its last start found it not unmounted.
    public var foundMounted: Bool
    /// Whether its header can't be read at all (no ext4 superblock on a
    /// real-sized disk): the worst damage there is.
    public var unreadable: Bool
    /// Whether replacing it (another size, a New Disk, or another image)
    /// sets it aside whole to recover from, rather than deleting it: so
    /// where a damaged one, or one that ever had a box. Set by the server.
    public var keptOnReplace: Bool

    public init(journal: Bool, errors: Int = 0, firstError: Double? = nil, foundMounted: Bool = false, unreadable: Bool = false,
                keptOnReplace: Bool = false) {
        self.journal = journal
        self.errors = errors
        self.firstError = firstError
        self.foundMounted = foundMounted
        self.unreadable = unreadable
        self.keptOnReplace = keptOnReplace
    }

    /// Whether files on it may be damaged. One with a journal that wasn't
    /// unmounted is put in order by it.
    public var isSuspect: Bool { unreadable || errors > 0 || foundMounted && !journal }

    /// Why files on it may be damaged; nil where nothing says so.
    public var warning: String? {
        guard isSuspect else { return nil }
        if unreadable { return "Its disk may be damaged: its header can't be read." }
        return errors > 0 ? "Its disk is damaged: Linux has found \(errors) error\(errors == 1 ? "" : "s") on it."
            : "Its disk may be damaged: it was still in use when its VM last ended, and it has no journal."
    }
}

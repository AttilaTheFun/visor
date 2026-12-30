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
    /// When the last was; nil from a server before 0.115 too.
    public var lastError: Double?
    /// Whether its last start found it not unmounted.
    public var foundMounted: Bool
    /// Whether its header can't be read at all (no ext4 superblock on a
    /// real-sized disk): the worst damage there is.
    public var unreadable: Bool
    /// Whether replacing it (another size, a New Disk, or another image)
    /// sets it aside whole to recover from, rather than deleting it: so
    /// where a damaged one, or one that ever had a box. Set by the server.
    public var keptOnReplace: Bool

    public init(journal: Bool, errors: Int = 0, firstError: Double? = nil, lastError: Double? = nil, foundMounted: Bool = false,
                unreadable: Bool = false, keptOnReplace: Bool = false) {
        self.journal = journal
        self.errors = errors
        self.firstError = firstError
        self.lastError = lastError
        self.foundMounted = foundMounted
        self.unreadable = unreadable
        self.keptOnReplace = keptOnReplace
    }

    /// Whether files on it may be damaged. One with a journal that wasn't
    /// unmounted is put in order by it.
    public var isSuspect: Bool { unreadable || errors > 0 || foundMounted && !journal }

    /// The errors counted on it and when, `time` putting a time (seconds since
    /// 1970) in words; nil where its header can't be read.
    public func errorsSaid(_ time: (Double) -> String) -> String? {
        guard !unreadable else { return nil }
        guard errors > 0 else { return "Disk errors: none" }
        var said = "Disk errors: \(errors)"
        if let firstError { said += ", first \(time(firstError))" }
        if let lastError { said += ", last \(time(lastError))" }
        return said
    }

    /// Why files on it may be damaged; nil where nothing says so.
    public var warning: String? {
        guard isSuspect else { return nil }
        if unreadable { return "Its disk may be damaged: its header can't be read." }
        return errors > 0 ? "Its disk is damaged: Linux has found \(errors) error\(errors == 1 ? "" : "s") on it."
            : "Its disk may be damaged: it was still in use when its VM last ended, and it has no journal."
    }
}

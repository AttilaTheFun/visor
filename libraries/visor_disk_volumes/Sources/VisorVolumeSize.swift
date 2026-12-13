// How big the Visor volume is made (decided 13 Dec 2026): a fixed size chosen
// once, at its creation, 256 GB unless the person asks for more, up to the
// disk's free space less what the Mac itself keeps. Fixed: its reserve and
// its quota are both that size, so the space is its own from the start and
// it never takes more. An APFS volume's quota can't be changed once it's
// made (macOS 27), so the size is set once.

public enum VisorVolumeSize {
    /// The size a new Visor volume is given unless the person types another.
    public static let defaultBytes: Int64 = 256 * ByteSize.gigabyte

    /// The least it may be made: room for the container's image, templates
    /// and a root filesystem, and some sessions.
    public static let minimumBytes: Int64 = 64 * ByteSize.gigabyte

    /// What the Mac keeps for itself, beside the Visor volume: 64 GB, or a
    /// tenth of the disk on a larger one.
    public static func hostMargin(capacity: Int64) -> Int64 {
        max(64 * ByteSize.gigabyte, capacity / 10)
    }

    /// The most it may be made in `container` now: its free space less the
    /// host's margin (0 when there's no room).
    public static func maximum(in container: APFSContainer) -> Int64 {
        max(0, container.free - hostMargin(capacity: container.capacity))
    }

    /// The size a new volume is offered: the default, or the most there's
    /// room for when that's less.
    public static func suggested(in container: APFSContainer) -> Int64 {
        min(defaultBytes, maximum(in: container))
    }

    /// Why `bytes` can't be the volume's size in `container`, for a person;
    /// nil when it can.
    public static func refusal(_ bytes: Int64, in container: APFSContainer) -> String? {
        let most = maximum(in: container)
        if most < minimumBytes {
            return "There's room for \(ByteSize.describe(most)) on this disk after the \(ByteSize.describe(hostMargin(capacity: container.capacity))) "
                + "the Mac keeps for itself: Visor's volume needs at least \(ByteSize.describe(minimumBytes)). Free some space first."
        }
        if bytes < minimumBytes {
            return "Visor's volume needs at least \(ByteSize.describe(minimumBytes))."
        }
        if bytes > most {
            return "At most \(ByteSize.describe(most)) here: the disk's \(ByteSize.describe(container.free)) free, less the "
                + "\(ByteSize.describe(hostMargin(capacity: container.capacity))) the Mac keeps for itself."
        }
        return nil
    }
}

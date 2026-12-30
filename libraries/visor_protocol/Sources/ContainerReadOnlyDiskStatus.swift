/// How one of the Sessions container's read-only disks stands, as its last
/// start had it (ContainerStatus.readOnlyDisks): where it's mounted, and
/// whether it's there. A disk whose file changed since it was added is left
/// off, and `off` says so; Settings offers "Check Again", which reads the
/// file afresh and compares its SHA-256.
public struct ContainerReadOnlyDiskStatus: Equatable, Sendable {
    /// Where it's mounted in the container.
    public var place: String
    /// Whether it was attached at the last start.
    public var attached: Bool
    /// Why it was left off, when it was; nil when it's there.
    public var off: String?

    public init(place: String, attached: Bool, off: String? = nil) {
        self.place = place
        self.attached = attached
        self.off = off
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["place": .string(place), "attached": .bool(attached)]
        if let off { o["off"] = .string(off) }
        return .object(o)
    }

    public init?(json: JSONValue) {
        guard let place = json["place"].string else { return nil }
        self.init(place: place, attached: json["attached"].bool ?? false, off: json["off"].string)
    }
}

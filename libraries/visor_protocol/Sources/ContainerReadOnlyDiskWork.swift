/// The reading of a read-only disk's file that's going on now, as the status
/// carries it (ContainerStatus.readOnlyDiskWork): adding a disk, or Check
/// Again, reads the whole file for its SHA-256, which takes a while for a
/// large disk, so the route answers at once and the reading goes on in the
/// background — one at a time. Settings shows how far it's got and offers
/// Cancel. When it's done the disk joins the list (or its start-status
/// changes); when it couldn't, `phase` is `.failed` and `message` says why,
/// until Cancel clears it.
public struct ContainerReadOnlyDiskWork: Equatable, Sendable {
    public enum Phase: String, Sendable {
        /// The file is being read.
        case reading
        /// The reading finished but the disk couldn't be added or matched;
        /// `message` says why.
        case failed
    }

    public enum Kind: String, Sendable {
        /// Adding a new disk.
        case add
        /// Check Again on a disk already in the list.
        case check
    }

    /// The place the disk is (or is to be) mounted at.
    public var place: String
    /// The file being read.
    public var path: String
    public var kind: Kind
    public var phase: Phase
    /// Bytes read so far.
    public var bytesRead: UInt64
    /// The file's size when the reading began.
    public var totalBytes: UInt64
    /// Why it failed, when `phase` is `.failed`; nil while reading.
    public var message: String?

    public init(place: String, path: String, kind: Kind, phase: Phase, bytesRead: UInt64, totalBytes: UInt64, message: String? = nil) {
        self.place = place
        self.path = path
        self.kind = kind
        self.phase = phase
        self.bytesRead = bytesRead
        self.totalBytes = totalBytes
        self.message = message
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = [
            "place": .string(place), "path": .string(path), "kind": .string(kind.rawValue),
            "phase": .string(phase.rawValue), "bytesRead": .number(Double(bytesRead)), "totalBytes": .number(Double(totalBytes)),
        ]
        if let message { o["message"] = .string(message) }
        return .object(o)
    }

    public init?(json: JSONValue) {
        guard let place = json["place"].string, let path = json["path"].string,
              let kind = json["kind"].string.flatMap(Kind.init(rawValue:)),
              let phase = json["phase"].string.flatMap(Phase.init(rawValue:))
        else { return nil }
        self.init(place: place, path: path, kind: kind, phase: phase,
                  bytesRead: ContainerReadOnlyDisk.whole(json["bytesRead"].double),
                  totalBytes: ContainerReadOnlyDisk.whole(json["totalBytes"].double),
                  message: json["message"].string)
    }
}

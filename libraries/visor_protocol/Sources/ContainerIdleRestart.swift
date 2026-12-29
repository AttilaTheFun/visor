// A container's restart that waits until none of its sessions works
// (docs/containers.md, "Restarting when idle"), as its status tells of it:
// who still works, or how the last one ended.

public struct ContainerIdleRestart: Equatable, Sendable {
    /// A session that still works, and at what.
    public struct Working: Equatable, Sendable {
        public var name: String
        /// "at work", or what it waits for or has in the background.
        public var what: String

        public init(name: String, what: String) {
            self.name = name
            self.what = what
        }
    }

    public enum Phase: String, Sendable {
        /// Its sessions finish what they do, and start nothing new.
        case waiting
        /// None works: it restarts.
        case restarting
        /// It gave up, and the sessions go on as before (`why`).
        case gaveUp
    }

    public var phase: Phase
    /// When it was asked for, and when it gives up, in seconds since 1970.
    public var since: Double
    public var until: Double
    public var working: [Working]
    /// How many sessions have something waiting for it.
    public var held: Int
    public var why: String?

    public init(phase: Phase, since: Double, until: Double, working: [Working] = [], held: Int = 0, why: String? = nil) {
        self.phase = phase
        self.since = since
        self.until = until
        self.working = working
        self.held = held
        self.why = why
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["phase": .string(phase.rawValue), "since": .number(since), "until": .number(until), "held": .number(Double(held)),
                                      "working": .array(working.map { .object(["name": .string($0.name), "what": .string($0.what)]) })]
        if let why { o["why"] = .string(why) }
        return .object(o)
    }

    public init?(json: JSONValue) {
        guard let phase = json["phase"].string.flatMap(Phase.init(rawValue:)), let since = json["since"].double,
              let until = json["until"].double else { return nil }
        self.init(phase: phase, since: since, until: until, held: json["held"].int ?? 0, why: json["why"].string)
        working = (json["working"].array ?? []).compactMap { one in
            one["name"].string.map { Working(name: $0, what: one["what"].string ?? "at work") }
        }
    }
}

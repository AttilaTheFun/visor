// An agent's program in the Sessions container, as `GET
// /api/container/programs` says (docs/containers.md, "Updating Claude Code
// and Codex"): the versions there, the newest published, and the agents that
// still run another than the one in use.

public struct ContainerAgentProgram: Equatable, Sendable, Identifiable {
    public var agent: AgentKind
    public var programs: AgentPrograms
    /// The version before it, still there to go back to.
    public var previous: String?
    /// The newest published, as last looked up.
    public var newest: String?
    /// The version this Visor was tested with.
    public var tested: String
    /// The version being installed.
    public var installing: String?
    /// The idle agents are being started again, or tried first.
    public var restarting = false
    /// Its running agents on another version than the one in use: those a
    /// restart cuts nothing short of, and the rest.
    public var idle = 0
    public var working = 0
    /// What went wrong last.
    public var problem: String?
    /// The session it failed its trial in, while that is still there.
    public var trial: String?

    public init(agent: AgentKind, programs: AgentPrograms, tested: String) {
        self.agent = agent
        self.programs = programs
        self.tested = tested
    }

    public var id: String { agent.rawValue }

    /// The version an agent started now runs.
    public var inUse: String? { programs.chosen ?? programs.image }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["agent": .string(agent.rawValue), "fetched": .array(programs.fetched.map { .string($0) }), "tested": .string(tested),
                                      "restarting": .bool(restarting), "idle": .number(Double(idle)), "working": .number(Double(working))]
        for (key, value) in [("image", programs.image), ("chosen", programs.chosen), ("previous", previous), ("newest", newest),
                             ("installing", installing), ("problem", problem), ("trial", trial)] {
            if let value { o[key] = .string(value) }
        }
        return .object(o)
    }

    public init?(json: JSONValue) {
        guard let agent = json["agent"].string.flatMap(AgentKind.init(wire:)), let tested = json["tested"].string else { return nil }
        self.init(agent: agent, programs: AgentPrograms(image: json["image"].string, fetched: json["fetched"].array?.compactMap(\.string) ?? [],
                                                        chosen: json["chosen"].string), tested: tested)
        previous = json["previous"].string
        newest = json["newest"].string
        installing = json["installing"].string
        restarting = json["restarting"].bool ?? false
        idle = json["idle"].int ?? 0
        working = json["working"].int ?? 0
        problem = json["problem"].string
        trial = json["trial"].string
    }

    /// What `GET /api/container/programs` answers.
    public static func list(json: JSONValue) -> [ContainerAgentProgram]? { json["programs"].array?.compactMap(ContainerAgentProgram.init(json:)) }
}

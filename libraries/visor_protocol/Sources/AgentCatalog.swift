/// A provider's models and its default, and its account, sent with
/// `welcome`.
public struct AgentCatalog: Codable, Hashable, Sendable {
    public var agent: AgentKind
    public var models: [AgentModel]
    public var defaultModel: String?
    /// The tool is installed on the host.
    public var available: Bool
    /// Something to tell whoever picks a model: that the tool is not
    /// logged in on this computer, say.
    public var note: String?
    /// How the agent is paid for here and how near its limits it is, once
    /// a session of it has said.
    public var account: AgentAccount?
    /// The routes it can be started by here, each with its models: beside
    /// its own, so a client that knows none sees one catalog an agent.
    public var routes: [AgentRouteCatalog] = []
    /// Why a route's list leaves models out (AgentRouteCatalog.leftOut).
    public var leftOut: String?

    public init(agent: AgentKind, models: [AgentModel], defaultModel: String? = nil, available: Bool = true, note: String? = nil,
                account: AgentAccount? = nil) {
        self.agent = agent
        self.models = models
        self.defaultModel = defaultModel
        self.available = available
        self.note = note
        self.account = account
    }

    /// The catalog of a session started by `route`: that route's models,
    /// and no account (another pays); its own where there's no route.
    public func by(_ route: AgentRoute?) -> AgentCatalog {
        guard let route else { return self }
        let found = routes.first { $0.route == route }
        var catalog = AgentCatalog(agent: agent, models: found?.models ?? [], defaultModel: found?.defaultModel, available: available && found != nil)
        catalog.leftOut = found?.leftOut
        return catalog
    }

    /// The agents installed on a computer, as its `catalogs` say, in the
    /// order they're offered; every one while it hasn't said (none).
    public static func installed(in catalogs: [AgentCatalog]) -> [AgentKind] {
        guard !catalogs.isEmpty else { return AgentKind.allCases.filter(\.runsNatively) }
        return AgentKind.allCases.filter { kind in catalogs.contains { $0.agent == kind && $0.available } }
    }

    /// What a session can be started with there: each agent installed, and
    /// after it the ways it can also be started.
    public static func choices(in catalogs: [AgentCatalog]) -> [AgentChoice] {
        installed(in: catalogs).flatMap { agent in
            [AgentChoice(agent)] + (catalogs.first { $0.agent == agent }?.routes ?? []).map { AgentChoice(agent, by: $0.route) }
        }
    }

    /// The model a session runs: its own, else the provider's default.
    public func model(matching id: String?) -> AgentModel? {
        let wanted = id ?? defaultModel
        if let wanted, let exact = models.first(where: { $0.id == wanted }) { return exact }
        // Claude reports the full name ("claude-fable-5-1") for an alias ("fable"),
        // and its list says which the alias stands for.
        if let wanted, let resolved = models.first(where: { $0.resolved == wanted })
            ?? models.first(where: { $0.resolved.map(Self.bare) == Self.bare(wanted) }) { return resolved }
        // The longest one: "z-ai/glm-5.3-flash-1224" is that flash, not "z-ai/glm-5.3".
        // Never another version: "claude-opus-5-6" isn't "claude-opus-5".
        if let wanted, let byPrefix = models.filter({ Self.name($0.id, isIn: wanted) && $0.canStand(for: wanted) })
            .max(by: { $0.id.count < $1.id.count }) { return byPrefix }
        // And its list names some by alias with a context mark ("opus[1m]",
        // "claude-fable-5-1[1m]"), which a reported or older name reaches
        // without the mark. Not for provider/model ids, where a name inside
        // another is a different model.
        if let wanted, !wanted.contains("/") {
            let plain = Self.bare(wanted)
            if let loose = models.first(where: {
                (Self.name(Self.bare($0.id), isIn: plain) || Self.name(plain, isIn: Self.bare($0.id))) && $0.canStand(for: wanted)
            }) { return loose }
        }
        return nil
    }

    /// A model's name without its context mark ("opus[1m]").
    static func bare(_ id: String) -> String { id.split(separator: "[").first.map(String.init) ?? id }

    /// Whether `full` holds `name` as the same version: what follows a
    /// version's number isn't more of it ("claude-opus-5" in
    /// "claude-opus-5-6"), though a date may follow ("-20251001").
    static func name(_ name: String, isIn full: String) -> Bool {
        guard let found = full.range(of: name) else { return false }
        guard name.last?.isNumber == true else { return true }
        let rest = full[found.upperBound...]
        if rest.first?.isNumber == true { return false }
        guard rest.first == "-" || rest.first == "." else { return true }
        return !(1...2).contains(rest.dropFirst().prefix(while: \.isNumber).count)
    }

    /// The model a turn ran on instead of the one chosen (nil: the
    /// default), when the agent fell back (a model busy or rate-limited);
    /// nil when it ran on the chosen one, or that can't be told here.
    public func fallback(from chosen: String?, to reported: String?) -> AgentModel? {
        guard let reported, isChosen(chosen, running: reported) == false else { return nil }
        return model(matching: reported) ?? AgentModel(id: reported, title: AgentCatalog.prettyModelName(Self.bare(reported)), efforts: [])
    }

    /// Whether `reported` is the chosen model, whatever names the two go
    /// by; nil when that can't be told here: the chosen one is unknown, or
    /// the other is and the chosen one doesn't say which it stands for.
    public func isChosen(_ chosen: String?, running reported: String?) -> Bool? {
        guard let reported else { return nil }
        if reported == chosen { return true }
        guard let wanted = model(matching: chosen) else { return nil }
        if let ran = model(matching: reported) { return ran.id == wanted.id }
        // Not in the list (an older one it fell back to): another, by name.
        guard wanted.resolved != nil, reported.hasPrefix("claude-") else { return nil }
        return false
    }

    /// A model id as a name: the catalog's title, or the id tidied up
    /// ("claude-haiku-4-5-20251001" → "Haiku 4.5").
    public func title(for id: String?) -> String? {
        if let model = model(matching: id) { return model.title }
        guard let id else { return nil }
        return AgentCatalog.prettyModelName(id)
    }

    public static func prettyModelName(_ id: String) -> String {
        let parts = id.split(separator: "-").map(String.init)
        var name: [String] = []
        var version: [String] = []
        for part in parts {
            if part == "claude" || part == "gpt" { continue }
            if part.allSatisfy(\.isNumber) {
                if part.count <= 2 { version.append(part) }
            } else {
                name.append(part.prefix(1).uppercased() + part.dropFirst())
            }
        }
        let head = name.joined(separator: " ")
        return version.isEmpty ? head : head + " " + version.joined(separator: ".")
    }

    public static func effortTitle(_ effort: String) -> String {
        switch effort {
        case "xhigh": "Extra high"
        case "ultra": "Ultra"
        default: effort.prefix(1).uppercased() + effort.dropFirst()
        }
    }
}

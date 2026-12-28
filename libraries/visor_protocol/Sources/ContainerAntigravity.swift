// Antigravity (Google's `agy`) in the Sessions container, as `GET
// /api/container` says (docs/containers.md, "Antigravity"): whether it's
// installed there (by a person's click, never by itself), which version,
// whether it's signed in, and the models it offers.

public struct ContainerAntigravity: Equatable, Sendable {
    public var installed: Bool
    /// The version it says it is; nil before it's been asked.
    public var version: String?
    /// Whether it's signed in there; nil before it's been asked.
    public var signedIn: Bool?
    /// Its installer is running.
    public var installing: Bool
    /// Why the last install, or removal, didn't work.
    public var problem: String?
    /// The models it says the account has.
    public var models: [AgentModel]
    public var defaultModel: String?

    public init(installed: Bool = false, version: String? = nil, signedIn: Bool? = nil, installing: Bool = false, problem: String? = nil,
                models: [AgentModel] = [], defaultModel: String? = nil) {
        self.installed = installed
        self.version = version
        self.signedIn = signedIn
        self.installing = installing
        self.problem = problem
        self.models = models
        self.defaultModel = defaultModel
    }

    /// Its models, as another agent's are listed.
    public var catalog: AgentCatalog { AgentCatalog(agent: .antigravity, models: models, defaultModel: defaultModel, available: installed) }

    var json: JSONValue {
        var o: [String: JSONValue] = ["installed": .bool(installed), "installing": .bool(installing)]
        if let version { o["version"] = .string(version) }
        if let signedIn { o["signedIn"] = .bool(signedIn) }
        if let problem { o["problem"] = .string(problem) }
        if !models.isEmpty { o["models"] = .array(models.map(\.json)) }
        if let defaultModel { o["defaultModel"] = .string(defaultModel) }
        return .object(o)
    }

    init?(json: JSONValue) {
        guard let installed = json["installed"].bool else { return nil }
        self.init(installed: installed, version: json["version"].string, signedIn: json["signedIn"].bool,
                  installing: json["installing"].bool ?? false, problem: json["problem"].string,
                  models: json["models"].array?.compactMap(AgentModel.init(json:)) ?? [], defaultModel: json["defaultModel"].string)
    }
}

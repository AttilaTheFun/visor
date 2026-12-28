/// An agent by a route, on a computer where both are installed: the models
/// it has that way.
public struct AgentRouteCatalog: Codable, Hashable, Sendable {
    public var route: AgentRoute
    public var models: [AgentModel]
    public var defaultModel: String?
    /// How many models it leaves out, and why, in words.
    public var leftOut: String?

    public init(route: AgentRoute, models: [AgentModel] = [], defaultModel: String? = nil) {
        self.route = route
        self.models = models
        self.defaultModel = defaultModel
    }

    var json: JSONValue {
        var o: [String: JSONValue] = ["route": .string(route.rawValue), "models": .array(models.map(\.json))]
        if let defaultModel { o["defaultModel"] = .string(defaultModel) }
        if let leftOut { o["leftOut"] = .string(leftOut) }
        return .object(o)
    }

    init?(json: JSONValue) {
        guard let route = json["route"].string else { return nil }
        self.init(route: AgentRoute(rawValue: route), models: json["models"].array?.compactMap(AgentModel.init(json:)) ?? [],
                  defaultModel: json["defaultModel"].string)
        leftOut = json["leftOut"].string
    }
}

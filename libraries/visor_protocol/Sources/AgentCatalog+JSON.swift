extension AgentCatalog {
    var json: JSONValue {
        var o: [String: JSONValue] = ["agent": .string(agent.rawValue), "models": .array(models.map(\.json)), "available": .bool(available)]
        if let defaultModel { o["defaultModel"] = .string(defaultModel) }
        if let note { o["note"] = .string(note) }
        if !routes.isEmpty { o["routes"] = .array(routes.map(\.json)) }
        if let account { o["account"] = account.json }
        return .object(o)
    }

    init?(json: JSONValue) {
        guard let agent = json["agent"].string.flatMap(AgentKind.init(wire:)), agent.startable else { return nil }
        self.init(agent: agent, models: json["models"].array?.compactMap(AgentModel.init(json:)) ?? [],
                  defaultModel: json["defaultModel"].string, available: json["available"].bool ?? true,
                  note: json["note"].string, account: AgentAccount(json: json["account"]))
        routes = json["routes"].array?.compactMap(AgentRouteCatalog.init(json:)) ?? []
    }
}

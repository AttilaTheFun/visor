extension ContainerDisk {
    public var json: JSONValue {
        var o: [String: JSONValue] = ["journal": .bool(journal), "errors": .number(Double(errors)), "foundMounted": .bool(foundMounted)]
        if let firstError { o["firstError"] = .number(firstError) }
        if let lastError { o["lastError"] = .number(lastError) }
        if unreadable { o["unreadable"] = .bool(true) }
        if keptOnReplace { o["keptOnReplace"] = .bool(true) }
        return .object(o)
    }

    /// Nil for what isn't one.
    public init?(json: JSONValue) {
        guard let journal = json["journal"].bool else { return nil }
        self.init(journal: journal, errors: json["errors"].int ?? 0, firstError: json["firstError"].double,
                  lastError: json["lastError"].double, foundMounted: json["foundMounted"].bool ?? false, unreadable: json["unreadable"].bool ?? false,
                  keptOnReplace: json["keptOnReplace"].bool ?? false)
    }
}

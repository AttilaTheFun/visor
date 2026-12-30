extension ContainerStatus {
    public var json: JSONValue {
        var o: [String: JSONValue] = ["type": .string("container"), "state": .string(state.rawValue), "enabled": .bool(enabled),
                                      "canRun": .bool(canRun), "processes": .number(Double(processes)),
                                      "errors": .array(errors.map { .string($0) })]
        if let cpus { o["cpus"] = .number(Double(cpus)) }
        if let memoryGiB { o["memoryGiB"] = .number(Double(memoryGiB)) }
        if let diskGiB { o["diskGiB"] = .number(Double(diskGiB)) }
        if let rosetta { o["rosetta"] = .bool(rosetta) }
        if let idleMinutes { o["idleMinutes"] = .number(Double(idleMinutes)) }
        if let image { o["image"] = .string(image) }
        if let since { o["since"] = .number(since) }
        if let relayPort { o["relayPort"] = .number(Double(relayPort)) }
        if let egress { o["egress"] = .string(egress) }
        if let held { o["held"] = .string(held) }
        if let preparing { o["preparing"] = .string(preparing) }
        if let disk { o["disk"] = disk.json }
        if newDiskWanted { o["newDiskWanted"] = .bool(true) }
        if let claudeSignedIn { o["claudeSignedIn"] = .bool(claudeSignedIn) }
        if let agents { o["agents"] = .array(agents.map { .string($0) }) }
        if let moves { o["moves"] = .array(moves.map { .string($0) }) }
        if let routes { o["routes"] = .object(routes.mapValues { .array($0.map(\.json)) }) }
        if let codexSignedIn { o["codexSignedIn"] = .bool(codexSignedIn) }
        if let codexSignInProblem { o["codexSignInProblem"] = .string(codexSignInProblem) }
        if let antigravity { o["antigravity"] = antigravity.json }
        if let idleRestart { o["idleRestart"] = idleRestart.json }
        if !readOnlyDisks.isEmpty { o["readOnlyDisks"] = .array(readOnlyDisks.map(\.json)) }
        if let readOnlyDiskWork { o["readOnlyDiskWork"] = readOnlyDiskWork.json }
        return .object(o)
    }

    /// Nil for what isn't one (no state it knows).
    public init?(json: JSONValue) {
        guard let state = json["state"].string.flatMap(ContainerState.init(rawValue:)) else { return nil }
        self.init(state: state, enabled: json["enabled"].bool ?? false, canRun: json["canRun"].bool ?? false, cpus: json["cpus"].int,
                  memoryGiB: json["memoryGiB"].int, idleMinutes: json["idleMinutes"].int, image: json["image"].string,
                  since: json["since"].double, processes: json["processes"].int ?? 0, relayPort: json["relayPort"].int,
                  egress: json["egress"].string, errors: json["errors"].array?.compactMap(\.string) ?? [],
                  held: json["held"].string, claudeSignedIn: json["claudeSignedIn"].bool)
        diskGiB = json["diskGiB"].int
        rosetta = json["rosetta"].bool
        preparing = json["preparing"].string
        disk = ContainerDisk(json: json["disk"])
        newDiskWanted = json["newDiskWanted"].bool ?? false
        agents = json["agents"].array?.compactMap(\.string)
        moves = json["moves"].array?.compactMap(\.string)
        codexSignedIn = json["codexSignedIn"].bool
        routes = json["routes"].object?.mapValues { $0.array?.compactMap(AgentRouteCatalog.init(json:)) ?? [] }
        codexSignInProblem = json["codexSignInProblem"].string
        antigravity = ContainerAntigravity(json: json["antigravity"])
        idleRestart = ContainerIdleRestart(json: json["idleRestart"])
        readOnlyDisks = json["readOnlyDisks"].array?.compactMap(ContainerReadOnlyDiskStatus.init(json:)) ?? []
        readOnlyDiskWork = ContainerReadOnlyDiskWork(json: json["readOnlyDiskWork"])
    }
}

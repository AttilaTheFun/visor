extension ServerControls.Settings {
    /// The container's CPUs and memory are `null` while they're the
    /// defaults.
    public var json: JSONValue {
        var o: [String: JSONValue] = ["authentication": .string(authentication), "lan": .bool(lan), "vpn": .bool(vpn), "sshEnabled": .bool(sshEnabled),
                 "proxyEnabled": .bool(proxyEnabled), "publicAddress": .string(publicAddress), "tlsIdentityPath": .string(tlsIdentityPath),
                 "detachAgents": .bool(detachAgents), "clientsKeepMessages": .bool(clientsKeepMessages),
                 "containerEnabled": .bool(containerEnabled), "containerImageDigest": .string(containerImageDigest),
                 "containerCPUs": containerCPUs.map { JSONValue.number(Double($0)) } ?? .null,
                 "containerMemoryGiB": containerMemoryGiB.map { JSONValue.number(Double($0)) } ?? .null,
                 "containerIdleMinutes": .number(Double(containerIdleMinutes))]
        o["adminContainerEnabled"] = .bool(adminContainerEnabled)
        o["adminContainerCPUs"] = adminContainerCPUs.map { JSONValue.number(Double($0)) } ?? .null
        o["adminContainerMemoryGiB"] = adminContainerMemoryGiB.map { JSONValue.number(Double($0)) } ?? .null
        o["containerDiskGiB"] = containerDiskGiB.map { JSONValue.number(Double($0)) } ?? .null
        o["adminContainerDiskGiB"] = adminContainerDiskGiB.map { JSONValue.number(Double($0)) } ?? .null
        o["adminContainerIdleMinutes"] = .number(Double(adminContainerIdleMinutes))
        o["adminContainerGitEmail"] = .string(adminContainerGitEmail)
        o["containerRosetta"] = .bool(containerRosetta)
        o["adminContainerRosetta"] = .bool(adminContainerRosetta)
        if let containerBoxes { o["containerBoxes"] = containerBoxes.json }
        o["containerSessionMemoryGiB"] = containerSessionMemoryGiB.map { JSONValue.number(Double($0)) } ?? .null
        o["adminContainerSessionMemoryGiB"] = adminContainerSessionMemoryGiB.map { JSONValue.number(Double($0)) } ?? .null
        o["containerImage"] = containerImage.address.isEmpty ? .null : containerImage.json
        o["adminContainerImage"] = adminContainerImage.address.isEmpty ? .null : adminContainerImage.json
        o["adminContainerImageDigest"] = .string(adminContainerImageDigest)
        if !containerReadOnlyDisks.isEmpty { o["containerReadOnlyDisks"] = .array(containerReadOnlyDisks.map(\.json)) }
        return .object(o)
    }

    public init(json: JSONValue) {
        let defaults = ServerControls.Settings()
        self.init(authentication: json["authentication"].string ?? defaults.authentication, lan: json["lan"].bool ?? defaults.lan,
                  vpn: json["vpn"].bool ?? defaults.vpn, sshEnabled: json["sshEnabled"].bool ?? defaults.sshEnabled,
                  proxyEnabled: json["proxyEnabled"].bool ?? defaults.proxyEnabled, publicAddress: json["publicAddress"].string ?? "",
                  tlsIdentityPath: json["tlsIdentityPath"].string ?? "", detachAgents: json["detachAgents"].bool ?? defaults.detachAgents,
                  clientsKeepMessages: json["clientsKeepMessages"].bool ?? defaults.clientsKeepMessages,
                  containerEnabled: json["containerEnabled"].bool ?? false, containerImageDigest: json["containerImageDigest"].string ?? "",
                  containerCPUs: json["containerCPUs"].int, containerMemoryGiB: json["containerMemoryGiB"].int,
                  containerIdleMinutes: json["containerIdleMinutes"].int ?? defaults.containerIdleMinutes)
        adminContainerEnabled = json["adminContainerEnabled"].bool ?? false
        adminContainerCPUs = json["adminContainerCPUs"].int
        adminContainerMemoryGiB = json["adminContainerMemoryGiB"].int
        containerDiskGiB = json["containerDiskGiB"].int
        adminContainerDiskGiB = json["adminContainerDiskGiB"].int
        adminContainerIdleMinutes = json["adminContainerIdleMinutes"].int ?? defaults.adminContainerIdleMinutes
        adminContainerGitEmail = json["adminContainerGitEmail"].string ?? ""
        containerRosetta = json["containerRosetta"].bool ?? false
        adminContainerRosetta = json["adminContainerRosetta"].bool ?? false
        containerBoxes = ContainerBoxes(json: json["containerBoxes"])
        containerSessionMemoryGiB = json["containerSessionMemoryGiB"].int
        adminContainerSessionMemoryGiB = json["adminContainerSessionMemoryGiB"].int
        containerImage = ContainerImageSetting(json: json["containerImage"]) ?? ContainerImageSetting()
        adminContainerImage = ContainerImageSetting(json: json["adminContainerImage"]) ?? ContainerImageSetting()
        adminContainerImageDigest = json["adminContainerImageDigest"].string ?? ""
        containerReadOnlyDisks = json["containerReadOnlyDisks"].array?.compactMap(ContainerReadOnlyDisk.init(json:)) ?? []
    }
}

extension ServerControls.ContainerLimits {
    public var json: JSONValue {
        var o: [String: JSONValue] = ["minimumCPUs": .number(Double(minimumCPUs)), "maximumCPUs": .number(Double(maximumCPUs)),
                 "defaultCPUs": .number(Double(defaultCPUs)), "minimumMemoryGiB": .number(Double(minimumMemoryGiB)),
                 "maximumMemoryGiB": .number(Double(maximumMemoryGiB)), "defaultMemoryCapGiB": .number(Double(defaultMemoryCapGiB)),
                 "minimumIdleMinutes": .number(Double(minimumIdleMinutes)), "maximumIdleMinutes": .number(Double(maximumIdleMinutes)),
                 "defaultIdleMinutes": .number(Double(defaultIdleMinutes)),
                 "minimumDiskGiB": .number(Double(minimumDiskGiB)), "maximumDiskGiB": .number(Double(maximumDiskGiB)),
                 "defaultDiskGiB": .number(Double(defaultDiskGiB)), "note": .string(note)]
        if let maximumSessionMemoryGiB { o["maximumSessionMemoryGiB"] = .number(Double(maximumSessionMemoryGiB)) }
        if let defaultSessionMemoryGiB { o["defaultSessionMemoryGiB"] = .number(Double(defaultSessionMemoryGiB)) }
        return .object(o)
    }

    /// Nil for what isn't one.
    public init?(json: JSONValue) {
        guard let maximumCPUs = json["maximumCPUs"].int, let maximumMemoryGiB = json["maximumMemoryGiB"].int else { return nil }
        let defaults = ServerControls.ContainerLimits(maximumCPUs: maximumCPUs, defaultCPUs: maximumCPUs, maximumMemoryGiB: maximumMemoryGiB)
        self.init(minimumCPUs: json["minimumCPUs"].int ?? defaults.minimumCPUs, maximumCPUs: maximumCPUs,
                  defaultCPUs: json["defaultCPUs"].int ?? defaults.defaultCPUs,
                  minimumMemoryGiB: json["minimumMemoryGiB"].int ?? defaults.minimumMemoryGiB, maximumMemoryGiB: maximumMemoryGiB,
                  defaultMemoryCapGiB: json["defaultMemoryCapGiB"].int ?? defaults.defaultMemoryCapGiB,
                  minimumIdleMinutes: json["minimumIdleMinutes"].int ?? defaults.minimumIdleMinutes,
                  maximumIdleMinutes: json["maximumIdleMinutes"].int ?? defaults.maximumIdleMinutes,
                  defaultIdleMinutes: json["defaultIdleMinutes"].int ?? defaults.defaultIdleMinutes, note: json["note"].string ?? "")
        minimumDiskGiB = json["minimumDiskGiB"].int ?? defaults.minimumDiskGiB
        maximumDiskGiB = json["maximumDiskGiB"].int ?? defaults.maximumDiskGiB
        defaultDiskGiB = json["defaultDiskGiB"].int ?? defaults.defaultDiskGiB
        maximumSessionMemoryGiB = json["maximumSessionMemoryGiB"].int
        defaultSessionMemoryGiB = json["defaultSessionMemoryGiB"].int
    }
}

extension ServerControls {
    public var json: JSONValue {
        var o: [String: JSONValue] = [
            "type": .string("settings"), "host": .string(host), "id": .string(id), "version": .string(version), "port": .number(Double(port)),
            "password": .string(password), "passwordSet": .bool(passwordSet), "listening": .bool(listening), "clientCount": .number(Double(clientCount)),
            "servesTLS": .bool(servesTLS), "sshPaths": .array(sshPaths.map { .string($0) }), "settings": settings.json,
            "apnsKeyID": .string(apnsKeyID), "apnsTeamID": .string(apnsTeamID), "apnsConfigured": .bool(apnsConfigured),
            "pushDevices": .number(Double(pushDevices)), "hasAdminToken": .bool(hasAdminToken),
        ]
        if let containerLimits { o["containerLimits"] = containerLimits.json }
        if let lastError { o["lastError"] = .string(lastError) }
        if let updateNotice { o["updateNotice"] = .string(updateNotice) }
        if !turnsAtRisk.isEmpty { o["turnsAtRisk"] = .array(turnsAtRisk.map { .string($0) }) }
        if !backgroundAtRisk.isEmpty { o["backgroundAtRisk"] = .array(backgroundAtRisk.map { .string($0) }) }
        if passwordUnreadable { o["passwordUnreadable"] = .bool(true) }
        if let reachableAddress { o["reachableAddress"] = .string(reachableAddress) }
        if let codes { o["codes"] = codes.json }
        if let detachingSet { o["detachingSet"] = .bool(detachingSet) }
        return .object(o)
    }

    /// Nil for anything that isn't one (an error's answer).
    public init?(json: JSONValue) {
        guard json["type"].string == "settings", !json["settings"].isNull else { return nil }
        self.init()
        host = json["host"].string ?? ""
        id = json["id"].string ?? ""
        version = json["version"].string ?? ""
        port = json["port"].int ?? port
        password = json["password"].string ?? ""
        passwordSet = json["passwordSet"].bool ?? !password.isEmpty
        listening = json["listening"].bool ?? false
        lastError = json["lastError"].string
        updateNotice = json["updateNotice"].string
        turnsAtRisk = (json["turnsAtRisk"].array ?? []).compactMap(\.string)
        backgroundAtRisk = (json["backgroundAtRisk"].array ?? []).compactMap(\.string)
        passwordUnreadable = json["passwordUnreadable"].bool ?? false
        reachableAddress = json["reachableAddress"].string
        codes = ConnectionCodes(json: json["codes"])
        clientCount = json["clientCount"].int ?? 0
        servesTLS = json["servesTLS"].bool ?? false
        sshPaths = (json["sshPaths"].array ?? []).compactMap(\.string)
        settings = Settings(json: json["settings"])
        detachingSet = json["detachingSet"].bool
        apnsKeyID = json["apnsKeyID"].string ?? ""
        apnsTeamID = json["apnsTeamID"].string ?? ""
        apnsConfigured = json["apnsConfigured"].bool ?? false
        pushDevices = json["pushDevices"].int ?? 0
        hasAdminToken = json["hasAdminToken"].bool ?? false
        containerLimits = ContainerLimits(json: json["containerLimits"])
    }
}

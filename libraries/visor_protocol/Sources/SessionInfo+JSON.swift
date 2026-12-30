extension SessionInfo {
    public var json: JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(id), "agent": .string(agent.rawValue), "cwd": .string(cwd), "title": .string(title),
            "busy": .bool(busy), "ended": .bool(ended), "skipPermissions": .bool(skipPermissions),
            "archived": .bool(archived), "created": .number(created),
        ]
        if let pendingApproval { o["pendingApproval"] = pendingApproval.json }
        if let route { o["route"] = .string(route.rawValue) }
        if let resumeCommand { o["resumeCommand"] = .string(resumeCommand) }
        if let model { o["model"] = .string(model) }
        if let effort { o["effort"] = .string(effort) }
        if let reportedModel { o["reportedModel"] = .string(reportedModel) }
        if modelAsked == true { o["modelAsked"] = .bool(true) }
        if let modelRefused { o["modelRefused"] = .string(modelRefused) }
        if let wrapperVersion { o["wrapperVersion"] = .string(wrapperVersion) }
        if let contextUsed { o["contextUsed"] = .number(Double(contextUsed)) }
        if !queued.isEmpty { o["queued"] = .array(queued.map(JSONValue.string)) }
        if !delivered.isEmpty { o["delivered"] = .array(delivered.map(JSONValue.string)) }
        if let contextLimit { o["contextLimit"] = .number(Double(contextLimit)) }
        if let contextCompacted { o["contextCompacted"] = .number(Double(contextCompacted)) }
        if let usage { o["usage"] = usage.json }
        if let goal { o["goal"] = .string(goal) }
        if let loopWake { o["loopWake"] = .number(loopWake) }
        if let loopCron { o["loopCron"] = .string(loopCron) }
        if !background.isEmpty { o["background"] = .array(background.map(\.json)) }
        if let turn, !turn.isIdle { o["turn"] = turn.json }
        if let memory { o["memory"] = .number(Double(memory)) }
        if let otherBranch { o["otherBranch"] = .string(otherBranch) }
        if let agentState { o["agentState"] = .string(agentState.rawValue) }
        if let container { o["container"] = container.json }
        if let system { o["system"] = .string(system) }
        if inContainer == true { o["inContainer"] = .bool(true) }
        if let parent { o["parent"] = .string(parent) }
        if let origin { o["origin"] = .string(origin.rawValue) }
        if !side.isEmpty { o["side"] = .array(side.map(\.json)) }
        if !subagents.isEmpty { o["subagents"] = .array(subagents.map(\.json)) }
        if !mcp.isEmpty { o["mcp"] = .array(mcp.map(\.json)) }
        if unreadMail > 0 { o["unreadMail"] = .number(Double(unreadMail)) }
        if let mailChanged { o["mailChanged"] = .number(mailChanged) }
        // Absent is on, as from a server that has no switch.
        if !notifications { o["notifications"] = .bool(false) }
        if let notificationsOff { o["notificationsOff"] = .array(notificationsOff.map { .string($0) }) }
        if let notification {
            o["notification"] = .object(["id": .string(notification.id), "text": .string(notification.text), "at": .number(notification.at)])
        }
        if let turnOrigin { o["turnOrigin"] = .string(turnOrigin.rawValue) }
        if let continuedAs { o["continuedAs"] = .string(continuedAs) }
        if let continuedFrom { o["continuedFrom"] = .string(continuedFrom) }
        if let placement { o["placement"] = .string(placement.rawValue) }
        if adminContainer == true { o["adminContainer"] = .bool(true) }
        if let adminPlacement { o["adminPlacement"] = adminPlacement.json }
        if let boxBytes { o["boxBytes"] = .number(boxBytes) }
        if actsAsOwner == true { o["actsAsOwner"] = .bool(true) }
        if pinned { o["pinned"] = .bool(true) }
        if let preview { o["preview"] = .string(preview) }
        if let updated { o["updated"] = .number(updated) }
        return .object(o)
    }

    public init?(json: JSONValue) {
        guard let id = json["id"].string, let agent = json["agent"].string.flatMap(AgentKind.init(wire:)),
              let cwd = json["cwd"].string, let title = json["title"].string else { return nil }
        self.init(id: id, agent: agent, cwd: cwd, title: title, busy: json["busy"].bool ?? false,
                  ended: json["ended"].bool ?? false, skipPermissions: json["skipPermissions"].bool ?? true,
                  archived: json["archived"].bool ?? false, resumeCommand: json["resumeCommand"].string,
                  model: json["model"].string, effort: json["effort"].string, created: json["created"].double ?? 0)
        pendingApproval = ApprovalRequest(json: json["pendingApproval"])
        route = json["route"].string.map(AgentRoute.init(rawValue:))
        contextUsed = json["contextUsed"].int
        reportedModel = json["reportedModel"].string
        modelAsked = json["modelAsked"].bool == true ? true : nil
        modelRefused = json["modelRefused"].string
        wrapperVersion = json["wrapperVersion"].string
        queued = json["queued"].array?.compactMap(\.string) ?? []
        delivered = json["delivered"].array?.compactMap(\.string) ?? []
        contextLimit = json["contextLimit"].int
        contextCompacted = json["contextCompacted"].int
        usage = SessionUsage(json: json["usage"])
        goal = json["goal"].string
        loopWake = json["loopWake"].double
        loopCron = json["loopCron"].string
        background = json["background"].array?.compactMap(StatusItem.init(json:)) ?? []
        turn = TurnState(json: json["turn"])
        memory = json["memory"].int64
        otherBranch = json["otherBranch"].string
        agentState = json["agentState"].string.flatMap(AgentState.init(rawValue:))
        container = SessionContainer(json: json["container"])
        system = json["system"].string
        inContainer = json["inContainer"].bool
        parent = json["parent"].string
        origin = json["origin"].string.flatMap(SessionOrigin.init(rawValue:))
        side = json["side"].array?.compactMap(SideQuestion.init(json:)) ?? []
        subagents = json["subagents"].array?.compactMap(SubagentInfo.init(json:)) ?? []
        mcp = json["mcp"].array?.compactMap(MCPSwitch.init(json:)) ?? []
        unreadMail = json["unreadMail"].int ?? 0
        mailChanged = json["mailChanged"].double
        notifications = json["notifications"].bool ?? true
        notificationsOff = json["notificationsOff"].array?.compactMap(\.string)
        if let id = json["notification"]["id"].string, let text = json["notification"]["text"].string {
            notification = SessionNotification(id: id, text: text, at: json["notification"]["at"].double ?? 0)
        }
        turnOrigin = json["turnOrigin"].string.flatMap(TurnOrigin.init(rawValue:))
        continuedAs = json["continuedAs"].string
        continuedFrom = json["continuedFrom"].string
        placement = json["placement"].string.flatMap(SessionPlacement.init(rawValue:))
        adminContainer = json["adminContainer"].bool == true ? true : nil
        adminPlacement = AdminPlacement(json: json["adminPlacement"])
        boxBytes = json["boxBytes"].double
        actsAsOwner = json["actsAsOwner"].bool == true ? true : nil
        pinned = json["pinned"].bool ?? false
        preview = json["preview"].string
        updated = json["updated"].double
    }
}

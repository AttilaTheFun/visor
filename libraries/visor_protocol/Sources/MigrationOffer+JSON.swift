extension MigrationOffer {
    public var json: JSONValue { json(sessionKey: "session") }

    /// As a backup or a session archive keeps it (`offer.json`). A session
    /// started by a route is under `routedSession` there: a Visor from
    /// before routes finds no offer it can read and restores nothing, rather
    /// than the plain agent on another account.
    public var keptJSON: JSONValue { json(sessionKey: session.route == nil ? "session" : "routedSession") }

    private func json(sessionKey: String) -> JSONValue {
        .object(["token": .string(token), "from": .string(from), sessionKey: session.json, "resumeID": .string(resumeID), "home": .string(home),
                 "files": .array(files.map(\.json))])
    }

    /// An offer as JSON has it. A server before 0.61 also listed the
    /// session's `projects`, which are passed over.
    public init?(json: JSONValue) {
        guard let token = json["token"].string, let session = SessionInfo(json: json["session"]) ?? SessionInfo(json: json["routedSession"]),
              let resumeID = json["resumeID"].string, let home = json["home"].string else { return nil }
        self.init(token: token, from: json["from"].string ?? "", session: session, resumeID: resumeID, home: home,
                  files: (json["files"].array ?? []).compactMap(MigrationFile.init(json:)))
    }
}

// agent-proxy's entries through the settings API (docs/agent-proxy-host-rules.md):
//
//   GET    /api/agent-proxy/entries         {entries: [...]}, each with
//                                           `tokenKept` (never a token's value)
//   GET    /api/agent-proxy/entries/<name>  that one
//   PUT    /api/agent-proxy/entries/<name>  the fields given set (url, auth: an
//                                           object or null, mcp, containers,
//                                           headers, withheldTools,
//                                           containerHost: a string or null,
//                                           sessions: their ids or null (the
//                                           owner's to add to), elsewhereOnly
//                                           (the owner's to take off),
//                                           readOnly, paths, query); a new one made with its url; the
//                                           entry as it is now
//   DELETE /api/agent-proxy/entries/<name>  taken out
//   POST   /api/agent-proxy/entries/<name>/check
//                                           whether an MCP entry answers now
//                                           (VisorServer+EntryCheck)
//   POST   /api/agent-proxy/entries/<name>/restart
//                                           the idle agents without it started
//                                           again (VisorServer+EntryRestarts)
//
// Admin routes, as every REST route is. A change is kept in settings.json,
// which the relay reads at each request it proxies (EntriesReader): live, with
// nothing restarted. The containers' agents are told of the MCP entries again
// at once (their Claude's `.claude.json`, read by each at its start).

import Foundation
import VisorProtocol

extension VisorServer {
    func restAgentProxyEntries(_ call: RESTCall) -> HTTPResponse {
        let name = call.parts.count == 3 ? call.parts[2] : nil
        let entries = settings.agentProxy?.entries ?? []
        switch (call.request.method, name) {
        case ("GET", nil):
            return .json(Self.encodedEntries(entries.map(entryJSON)))
        case ("GET", let name?):
            guard let entry = entries.first(where: { $0.name == name }) else {
                return HTTPResponse(404, Envelope.error("There's no entry \(name).").encoded())
            }
            return .json(Self.encodedObject(entryJSON(entry)))
        case ("PUT", let name?):
            if let why = AgentProxySettings.Entry.nameProblem(name) { return HTTPResponse(400, Envelope.error(why).encoded()) }
            let current = entries.first(where: { $0.name == name })
            switch Self.changedEntry(current, name: name, body: Data(call.request.body.utf8)) {
            case .failure(let why):
                return HTTPResponse(400, Envelope.error(why.message).encoded())
            case .success(let entry):
                if !isOwner(call.request), let why = refusalToOthers(current, entry) { return HTTPResponse(403, Envelope.error(why).encoded()) }
                if let why = (settings.agentProxy ?? AgentProxySettings()).clash(entry) {
                    return HTTPResponse(400, Envelope.error(why).encoded())
                }
                var proxy = (settings.agentProxy ?? AgentProxySettings()).setting(entry)
                // An MCP entry is served by the pass-through: made where there's none.
                if entry.mcp, proxy.mcp == nil { proxy.mcp = AgentProxySettings.MCP() }
                if entry.isForThisComputer { Self.makePassThroughToken() }
                settings.agentProxy = proxy
                Self.log("agent-proxy: entry \(name) \(current == nil ? "added" : "changed"): \(Self.shownAddress(entry.url))")
                containerSettingsChanged()
                return .json(Self.encodedObject(entryJSON(entry)))
            }
        case ("DELETE", let name?):
            guard let without = settings.agentProxy?.removing(entry: name) else {
                return HTTPResponse(404, Envelope.error("There's no entry \(name).").encoded())
            }
            // Made again it would be for every session.
            if entries.contains(where: { $0.name == name && $0.sessions != nil }), !isOwner(call.request) {
                return HTTPResponse(403, Envelope.error("\(name) is for named sessions, so it's the owner's to remove, in Visor's Settings. "
                    + "Its sessions can be taken off its list: then nobody has it.").encoded())
            }
            settings.agentProxy = without
            Self.log("agent-proxy: entry \(name) taken out")
            containerSettingsChanged()
            return .json(Self.encodedEntries(without.entries.map(entryJSON)))
        default:
            return HTTPResponse(404, "{\"error\":\"not found\"}")
        }
    }

    /// What of a change from `current` (nil: a new one) to `next` only the
    /// owner may make, and why: a session let in that a list keeps out, by
    /// the entry itself or by another at its server, and a mark taken off.
    private func refusalToOthers(_ current: AgentProxySettings.Entry?, _ next: AgentProxySettings.Entry) -> String? {
        if Self.opensToMore(current, next) { return "Which sessions \(next.name) is for is the owner's to set, in Visor's Settings." }
        if current?.elsewhereOnly == true, !next.elsewhereOnly { return "Letting \(next.name) reach this computer itself is the owner's, in Visor's Settings." }
        guard current?.url != next.url else { return nil }
        if current?.sessions != nil { return "\(next.name) is for named sessions, so its address is the owner's to change, in Visor's Settings." }
        let server = AgentProxySettings.Entry.server(at: next.url)
        let listed = settings.agentProxy?.entries.first { $0.name != next.name && $0.sessions != nil && AgentProxySettings.Entry.server(at: $0.url) == server }
        return listed.map { "\($0.name) is at that address, for named sessions: another entry there is the owner's to make, in Visor's Settings." }
    }

    /// Whether `next` lets in a session that `current`'s list doesn't.
    static func opensToMore(_ current: AgentProxySettings.Entry?, _ next: AgentProxySettings.Entry) -> Bool {
        guard let listed = current?.sessions else { return false }
        return next.sessions.map { !Set($0).isSubset(of: listed) } ?? true
    }

    struct EntryRefusal: Error {
        let message: String
    }

    /// `current` (nil: a new one) with the JSON object `body`'s fields set:
    /// `url`, `auth` (an object, or null for none), `mcp`, `containers`.
    static func changedEntry(_ current: AgentProxySettings.Entry?, name: String, body: Data) -> Result<AgentProxySettings.Entry, EntryRefusal> {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return .failure(EntryRefusal(message: "Send a JSON object of the fields to set: url, auth, mcp, containers, headers, withheldTools, containerHost, readOnly, paths, query."))
        }
        let known: Set<String> = ["name", "url", "auth", "mcp", "containers", "headers", "withheldTools", "containerHost", "readOnly", "paths", "query", "sessions", "elsewhereOnly", "guestURL",
                                  "tokenKept", "without"]
        if let unknown = object.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(EntryRefusal(message: "\(unknown) isn't an entry's field."))
        }
        var entry: AgentProxySettings.Entry
        if let current {
            entry = current
        } else {
            guard let url = object["url"] as? String else {
                return .failure(EntryRefusal(message: "There's no entry \(name) yet: give its url to make one."))
            }
            // A new one is the Sessions container's alone, until more is asked for.
            entry = AgentProxySettings.Entry(name: name, url: url, containers: [AgentProxySettings.Entry.sessionsContainer])
        }
        if let value = object["url"] {
            guard let url = value as? String else { return .failure(EntryRefusal(message: "url is a string.")) }
            entry.url = url
        }
        if let value = object["auth"] {
            if value is NSNull {
                entry.auth = nil
            } else {
                guard let auth = value as? [String: Any], let header = auth["header"] as? String, let token = auth["token"] as? String else {
                    return .failure(EntryRefusal(message: "auth is {header, token, prefix?, sessionHeader?}, or null for none."))
                }
                let prefix = auth["prefix"] as? String, session = auth["sessionHeader"] as? String
                if let extra = auth.keys.sorted().first(where: { !["header", "token", "prefix", "sessionHeader"].contains($0) }) {
                    return .failure(EntryRefusal(message: "auth's \(extra) isn't one of its fields."))
                }
                entry.auth = .init(header: header, token: token, prefix: prefix, sessionHeader: session)
            }
        }
        if let value = object["mcp"] {
            guard let mcp = value as? Bool else { return .failure(EntryRefusal(message: "mcp is true or false.")) }
            entry.mcp = mcp
        }
        if let value = object["readOnly"] {
            guard let readOnly = value as? Bool else { return .failure(EntryRefusal(message: "readOnly is true or false.")) }
            entry.readOnly = readOnly
        }
        if let value = object["paths"] {
            guard let paths = value as? [String] else { return .failure(EntryRefusal(message: "paths is a list of paths (/files).")) }
            entry.paths = paths
        }
        if let value = object["elsewhereOnly"] {
            guard let only = value as? Bool else { return .failure(EntryRefusal(message: "elsewhereOnly is true or false.")) }
            entry.elsewhereOnly = only
        }
        if let value = object["query"] {
            guard let query = value as? Bool else { return .failure(EntryRefusal(message: "query is true or false.")) }
            entry.query = query
        }
        if let value = object["containers"] {
            guard let containers = value as? [String] else { return .failure(EntryRefusal(message: "containers is a list: sessions, admin, mac.")) }
            entry.containers = containers
        }
        if let value = object["headers"] {
            guard let headers = value as? [String: String] else { return .failure(EntryRefusal(message: "headers is an object of names and values.")) }
            entry.headers = headers
        }
        if let value = object["withheldTools"] {
            guard let tools = value as? [String] else { return .failure(EntryRefusal(message: "withheldTools is a list of tools' names.")) }
            entry.withheldTools = tools
        }
        if let value = object["containerHost"] {
            if value is NSNull {
                entry.containerHost = nil
            } else {
                guard let host = value as? String else { return .failure(EntryRefusal(message: "containerHost is a host and port, or null for none.")) }
                entry.containerHost = host
            }
        }
        if let value = object["sessions"] {
            if value is NSNull {
                entry.sessions = nil
            } else {
                guard let sessions = value as? [String] else { return .failure(EntryRefusal(message: "sessions is a list of sessions' ids, or null for every one.")) }
                entry.sessions = sessions
            }
        }
        if let problem = entry.problem { return .failure(EntryRefusal(message: problem)) }
        return .success(entry)
    }

    /// An entry as the API says it, and whether its token is kept (never its value).
    func entryJSON(_ entry: AgentProxySettings.Entry) -> [String: Any] {
        var object: [String: Any] = ["name": entry.name, "url": entry.url, "mcp": entry.mcp, "containers": entry.containers,
                                     "headers": entry.headers, "withheldTools": entry.withheldTools,
                                     "containerHost": entry.containerHost.map { $0 as Any } ?? NSNull(),
                                     "readOnly": entry.readOnly, "paths": entry.paths, "query": entry.query,
                                     "elsewhereOnly": entry.elsewhereOnly]
        object["sessions"] = entry.sessions.map { $0 as Any } ?? NSNull()
        // Where containers reach one that's on this computer itself.
        if let here = entry.onThisComputer { object["guestURL"] = "http://\(entry.guestHost):\(here.port)" }
        if entry.mcp {
            let without = sessionsWithout(entry: entry.name)
            object["without"] = ["idle": without.idle.count, "working": without.working.count]
        }
        if let auth = entry.auth {
            var said: [String: Any] = ["header": auth.header, "token": auth.token]
            if let prefix = auth.prefix { said["prefix"] = prefix }
            if let session = auth.sessionHeader { said["sessionHeader"] = session }
            object["auth"] = said
            object["tokenKept"] = !(Self.secrets.get(AgentProxySettings.secretKey(auth.token)) ?? "").isEmpty
        } else {
            object["auth"] = NSNull()
        }
        return object
    }

    static func encodedEntries(_ entries: [[String: Any]]) -> String { encodedObject(["entries": entries]) }

    static func encodedObject(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

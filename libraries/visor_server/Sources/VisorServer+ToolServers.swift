// tool_servers, for a session that may administer Visor
// (VisorServer+Administering): agent-proxy's entries listed and checked, and
// an MCP one's reach made smaller (narrow, withhold, remove). The one thing
// it adds is an MCP server for the admin container alone, with no token, at
// an address no other has, and marked so that no call to it ever reaches this
// computer itself, where other programs' ports are (`elsewhereOnly`). What gives
// agents more is the owner's, in Settings: a token, a place, a session on a
// list, a withheld tool given back. No token's value or name is said.

import Foundation
import VisorProtocol
import VisorSystem

extension VisorServer {
    /// Names a new entry never takes: the pass-through puts the admin key on
    /// calls to `nimbus`, gives containers the first two unasked, and once
    /// answered `gh` itself.
    static let heldServerNames: Set<String> = ["nimbus", "nimbus-devices", "gh"]
    private static let ownerSets = "The computer's owner can, in Visor's Settings, Proxy & MCP Servers."

    func answerToolServers(fields: [String: JSONValue], asker: SessionRecord) async -> (ok: Bool, text: String) {
        let action = fields["action"]?.string ?? "", name = (fields["name"]?.string ?? "").trimmingCharacters(in: .whitespaces)
        let entries = settings.agentProxy?.entries ?? []
        if action == "list" {
            return (true, entries.isEmpty ? "None: agents have Visor's own tools alone." : entries.map(described).joined(separator: "\n"))
        }
        guard ["check", "add", "narrow", "withhold", "remove"].contains(action) else {
            return (false, "tool_servers' `action` is list, check, add, narrow, withhold or remove.")
        }
        let answer: (ok: Bool, text: String)
        if action == "add" {
            answer = await addedServer(name, url: (fields["url"]?.string ?? "").trimmingCharacters(in: .whitespaces), asker)
        } else if let entry = entries.first(where: { $0.name == name }) {
            if !entry.mcp {
                answer = (false, "\(name) isn't an MCP server: such an entry is only listed here. \(Self.ownerSets)")
            } else {
                switch action {
                case "check":
                    switch await Self.checked(entry) {
                    case .success(let tools): return (true, "\(name) answers, with \(tools) tool\(tools == 1 ? "" : "s").")
                    case .failure(let why): return (true, "\(name) can't be used now: \(why.message)")
                    }
                case "narrow": answer = narrowed(entry, fields)
                case "withhold": answer = withheld(entry, fields)
                default: answer = removed(entry)
                }
            }
        } else {
            answer = (false, "There's no entry \(name.isEmpty ? "without a name: give `name`" : name). The list action says which there are.")
        }
        if action != "check" { auditTool("tool_servers \(action)", answer, by: asker) }
        return answer
    }

    /// An entry as an agent is told it: its headers by name alone, and its
    /// address without what could be a secret in it.
    private func described(_ entry: AgentProxySettings.Entry) -> String {
        var parts = [entry.mcp ? "MCP server" : entry.readOnly ? "address, reads only" : "address", Self.shownAddress(entry.url),
                     "for " + entry.containers.joined(separator: ", ")]
        if let sessions = entry.sessions {
            parts.append(sessions.isEmpty ? "no session on its list" : "its sessions alone: " + sessions.map { id in
                session(id).map { "“\($0.displayName)” (\(id))" } ?? id
            }.joined(separator: ", "))
        }
        if let auth = entry.auth {
            parts.append((Self.secrets.get(AgentProxySettings.secretKey(auth.token)) ?? "").isEmpty ? "its token isn't set" : "its token is set")
        } else {
            parts.append("no token")
        }
        if !entry.headers.isEmpty { parts.append("headers " + entry.headers.keys.sorted().joined(separator: ", ")) }
        if entry.elsewhereOnly { parts.append("never on this computer itself") }
        if !entry.withheldTools.isEmpty { parts.append("withholds " + entry.withheldTools.joined(separator: ", ")) }
        return "\(entry.name): " + parts.joined(separator: "; ")
    }

    /// `url` without a user, a password, a query or a fragment.
    static func shownAddress(_ url: String) -> String {
        guard var parts = URLComponents(string: url) else { return "an address that can't be read" }
        let hidden = parts.user != nil || parts.password != nil || parts.query != nil
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        return (parts.string ?? "") + (hidden ? " (and more, not shown)" : "")
    }

    private func set(_ entry: AgentProxySettings.Entry) -> String? {
        let proxy = settings.agentProxy ?? AgentProxySettings()
        if let why = entry.problem ?? proxy.clash(entry) { return why }
        var next = proxy.setting(entry)
        if next.mcp == nil { next.mcp = AgentProxySettings.MCP() }
        settings.agentProxy = next
        Self.log("agent-proxy: entry \(entry.name) changed by an admin session (tool_servers)")
        return nil
    }

    private func narrowed(_ entry: AgentProxySettings.Entry, _ fields: [String: JSONValue]) -> (ok: Bool, text: String) {
        var next = entry, done: [String] = []
        if let given = fields["containers"], !given.isNull {
            guard let places = given.array?.compactMap(\.string), places.count == given.array?.count, !places.isEmpty else {
                return (false, "`containers` is the places it keeps: at least one of \(entry.containers.joined(separator: ", ")). To take it away everywhere, remove it.")
            }
            if let more = places.first(where: { !entry.containers.contains($0) }) {
                return (false, "\(entry.name) isn't for \(more), and this only takes places away. \(Self.ownerSets)")
            }
            next.containers = entry.containers.filter(places.contains)
            done.append("it is for \(next.containers.joined(separator: ", ")) now")
        }
        if let given = fields["sessionsOff"], !given.isNull {
            guard let off = given.array?.compactMap(\.string), off.count == given.array?.count, !off.isEmpty else {
                return (false, "`sessions_off` is a list of sessions' ids.")
            }
            guard let listed = entry.sessions else {
                return (false, "\(entry.name) has no list of sessions: it is for all in its places. Starting one is the owner's. \(Self.ownerSets)")
            }
            if let missing = off.first(where: { !listed.contains($0) }) { return (false, "\(missing) isn't on \(entry.name)'s list.") }
            next.sessions = listed.filter { !off.contains($0) }
            done.append("off its list: \(off.joined(separator: ", "))" + (next.sessions?.isEmpty == true ? " (nobody is on it now)" : ""))
        }
        guard !done.isEmpty else { return (false, "narrow needs `containers`, the places it keeps, or `sessions_off`.") }
        guard next != entry else { return (false, "That's how \(entry.name) is already.") }
        if let why = set(next) { return (false, why) }
        return (true, "\(entry.name): " + done.joined(separator: "; ") + ". It holds from the next call.")
    }

    private func withheld(_ entry: AgentProxySettings.Entry, _ fields: [String: JSONValue]) -> (ok: Bool, text: String) {
        guard let given = fields["withheldTools"]?.array, case let tools = given.compactMap(\.string), !tools.isEmpty, tools.count == given.count else {
            return (false, "withhold needs `withheld_tools`: the tools' names.")
        }
        var next = entry
        for tool in tools where !next.withheldTools.contains(tool) { next.withheldTools.append(tool) }
        guard next != entry else { return (false, "\(entry.name) withholds those already.") }
        if let why = set(next) { return (false, why) }
        return (true, "\(entry.name) withholds \(next.withheldTools.joined(separator: ", ")) from every agent now. Giving one back is the owner's, in Visor's Settings.")
    }

    private func removed(_ entry: AgentProxySettings.Entry) -> (ok: Bool, text: String) {
        // Added again, it would be without them.
        if entry.sessions != nil {
            return (false, "\(entry.name) is for named sessions, so removing it is the owner's. Take its sessions off its list instead "
                + "(narrow, `sessions_off`): then nobody has it. \(Self.ownerSets)")
        }
        if !entry.withheldTools.isEmpty { return (false, "\(entry.name) withholds tools, so removing it is the owner's. \(Self.ownerSets)") }
        guard let without = settings.agentProxy?.removing(entry: entry.name) else { return (false, "There's no entry \(entry.name).") }
        let was = described(entry)
        settings.agentProxy = without
        Self.log("agent-proxy: entry \(entry.name) taken out by an admin session (tool_servers)")
        return (true, "Removed \(was)." + (entry.auth == nil ? "" : " Its token stays where the owner keeps it, unused.")
            + " Agents that run now still list it until they next start; its calls are refused.")
    }

    /// A new MCP server for the admin container alone.
    private func addedServer(_ name: String, url: String, _ asker: SessionRecord) async -> (ok: Bool, text: String) {
        let entry = AgentProxySettings.Entry(name: name, url: url, mcp: true, containers: [AgentProxySettings.Entry.adminContainer], elsewhereOnly: true)
        if let why = refusalOfNew(entry) { return (false, why) }
        let host = entry.destination?.host ?? "", port = entry.destination?.port
        let place = ServerPlatform.current.host.place
        // Those a second way to would get round: their tools withheld, or their sessions named.
        let guarded = (settings.agentProxy?.entries ?? []).filter { $0.sessions != nil || !$0.withheldTools.isEmpty }.map { ($0.name, $0.url) }
            + (settings.agentProxy?.mcp?.upstreams ?? []).filter { !$0.withheldTools.isEmpty }.map { ($0.name, $0.url) }
        // Looked up off the main actor: a name can take its time.
        let found = await Task.detached { () -> (place: HostPlace, same: String?) in
            let there = place(host)
            guard case .elsewhere(let addresses) = there else { return (there, nil) }
            let same = guarded.first { _, url in
                guard let other = AgentProxySettings.Entry(name: "", url: url).destination, other.port == port,
                      case .elsewhere(let theirs) = place(other.host) else { return false }
                return !Set(addresses).isDisjoint(with: theirs)
            }
            return (there, same?.0)
        }.value
        switch found.place {
        case .unknown: return (false, "\(host) can't be looked up from this computer, so \(name) wasn't added.")
        case .here: return (false, "\(host) is this computer itself, where other programs listen: \(name) wasn't added. \(Self.ownerSets)")
        case .elsewhere: break
        }
        if let same = found.same {
            return (false, "\(host) leads to where \(same) is, which is for named sessions or withholds tools: \(name) wasn't added. \(Self.ownerSets)")
        }
        // Meanwhile the switch may have gone off, or the name been taken.
        guard administrator(session: asker.info.id, agent: asker.move?.agent) === asker else { return (false, Self.notAnAdministrator) }
        if let why = refusalOfNew(entry) ?? set(entry) { return (false, why) }
        return (true, "Added \(name), an MCP server at \(Self.shownAddress(url)), for the admin container alone, with no token. "
            + "Its calls never reach this computer itself. "
            + "An agent has it once it has started again. A token or another place is the owner's to give, in Visor's Settings.")
    }

    private func refusalOfNew(_ entry: AgentProxySettings.Entry) -> String? {
        if let why = AgentProxySettings.Entry.nameProblem(entry.name) { return why }
        let proxy = settings.agentProxy
        if proxy?.entries.contains(where: { $0.name == entry.name }) == true {
            return "There's an entry \(entry.name) already: its address and token are the owner's to change. \(Self.ownerSets)"
        }
        if Self.heldServerNames.contains(entry.name) || proxy?.mcp?.upstreams.contains(where: { $0.name == entry.name }) == true
            || settings.mcpEndpoints.contains(where: { $0.name == entry.name }) {
            return "\(entry.name) is a name Visor holds: give the server another. \(Self.ownerSets)"
        }
        if let parts = URLComponents(string: entry.url), parts.user != nil || parts.password != nil {
            return "An address with a user or a password in it isn't taken: tokens are the owner's to set. \(Self.ownerSets)"
        }
        if let why = entry.problem ?? (proxy ?? AgentProxySettings()).clash(entry) { return why }
        // A second way to a server would get round the first's list and withheld tools.
        let server = AgentProxySettings.Entry.server(at: entry.url)
        let held = (proxy?.entries.map { ($0.name, $0.url) } ?? []) + (proxy?.mcp?.upstreams.map { ($0.name, $0.url) } ?? [])
            + settings.mcpEndpoints.map { ($0.name, $0.url) }
        return held.first { AgentProxySettings.Entry.server(at: $0.1) == server }
            .map { "\($0.0) is at that host and port already, whatever the path: \(entry.name) wasn't added. \(Self.ownerSets)" }
    }
}

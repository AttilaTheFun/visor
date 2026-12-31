// The container agents that run without an MCP entry they could have: one is
// told of its servers as it starts, so a server added since is missing until
// its next start. Settings says how many there are, and restarts the idle
// ones when the person asks (`POST /api/agent-proxy/entries/<name>/restart`,
// an admin's). A working one is never cut short: it has the server from its
// next start, whenever that is. An entry's address, token or withheld tools
// changed takes none: the pass-through reads them at each call.

import Foundation
import VisorProtocol

extension VisorServer {
    /// The MCP entries an agent of `kind` started in `placed` now is told of,
    /// by name; none for a kind that isn't told of any there.
    func entriesTold(_ kind: AgentKind, in placed: PlacedContainer) -> Set<String> {
        let told = switch kind {
        case .claude: true
        case .codex: placed == .sessions
        case .antigravity, .unavailable: false
        }
        guard told else { return [] }
        let lease = placed == .admin ? AgentProxySettings.adminLease : AgentProxySettings.sessionsLease
        return Set(Self.containerMCPEntries(settings.agentProxy, lease: lease).keys)
    }

    /// The sessions whose running agents started without `name` and would
    /// have it started again: those a restart cuts nothing short of, and the
    /// rest.
    func sessionsWithout(entry name: String) -> (idle: [SessionRecord], working: [SessionRecord]) {
        let named = settings.agentProxy?.entries.first { $0.name == name }?.sessions
        let without = sessions.filter { record in
            // One its list leaves out would be refused it anyway.
            if let named, !named.contains(record.info.id) { return false }
            guard let given = record.startedWithEntries, !given.contains(name), !record.info.archived, record.info.agentState == .running,
                  let placed = container(of: record) else { return false }
            return entriesTold(record.info.agent, in: placed).contains(name)
        }
        let idle = without.filter { restartCutsNothing($0) && $0.info.queued.isEmpty && !Self.justSent($0) }
        return (idle, without.filter { record in !idle.contains { $0 === record } })
    }

    func restRestartForEntry(_ call: RESTCall) -> HTTPResponse {
        let name = call.parts[2]
        guard let entry = settings.agentProxy?.entries.first(where: { $0.name == name }) else {
            return HTTPResponse(404, Envelope.error("There's no entry \(name).").encoded())
        }
        for record in sessionsWithout(entry: name).idle {
            Self.log("\(record.info.title) (\(record.info.id)): its agent starts again, for the MCP server \(name)")
            broadcast(record.apply(.notice(Self.dated("This session's agent started again: it has the MCP server \(name) now."))), session: record)
            resumeDriven(record, why: "restarting, for the MCP server \(name), the agent of")
        }
        return .json(Self.encodedObject(entryJSON(entry)))
    }
}

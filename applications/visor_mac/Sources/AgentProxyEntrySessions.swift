// Which sessions an MCP server is for, among those in the containers it's
// switched on for: all of them, or those named here. The list is the
// owner's: a tool can only take a session off it
// (VisorServer+AgentProxyEntries).

import SwiftUI
import VisorProtocol

@MainActor
struct AgentProxyEntrySessions: View {
    let name: String
    /// Those on its list, by id; nil: every one.
    let listed: [String]?
    /// The containers' sessions, for their names and to choose from.
    let offered: [SessionInfo]
    /// The list as it is to be; nil: every session.
    let set: ([String]?) -> Void

    var body: some View {
        Toggle("Only for sessions chosen here", isOn: Binding(get: { listed != nil }, set: { on in set(on ? [] : nil) }))
            .accessibilityIdentifier("entry-named-\(name)")
        if let listed {
            Text(listed.isEmpty ? "No session is chosen: every call is refused." : "Every other session's calls are refused, one made or moved in later too.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Sessions (\(listed.count))") {
                ForEach(offered) { session in
                    Toggle(session.title, isOn: Binding(get: { listed.contains(session.id) }, set: { on in
                        set(on ? listed + [session.id] : listed.filter { $0 != session.id })
                    }))
                    .accessibilityIdentifier("entry-session-\(name)-\(session.id)")
                }
                // One on the list that's in no container now.
                ForEach(listed.filter { id in !offered.contains { $0.id == id } }, id: \.self) { id in
                    Toggle("\(id) (in no container now)", isOn: Binding(get: { true }, set: { on in
                        if !on { set(listed.filter { $0 != id }) }
                    }))
                }
            }
        }
    }
}

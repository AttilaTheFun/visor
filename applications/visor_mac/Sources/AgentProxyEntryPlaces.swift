// Where one of agent-proxy's entries applies, as switches: the Sessions
// container, the admin container, and, for an MCP server, the sessions run
// on this Mac itself.

import SwiftUI

struct AgentProxyEntryPlaces: View {
    /// The places' names, as the entry's `containers`.
    @Binding var places: [String]
    var mcp: Bool

    static let all: [(name: String, title: String)] = [("sessions", "Sessions container"), ("admin", "Admin container"),
                                                       ("mac", "Sessions on this Mac itself")]

    var body: some View {
        ForEach(Self.all.filter { mcp || $0.name != "mac" }, id: \.name) { place in
            Toggle(place.title, isOn: Binding(get: { places.contains(place.name) }, set: { on in
                // In the list's own order, whatever was switched first.
                places = Self.all.map(\.name).filter { $0 == place.name ? on : places.contains($0) }
            }))
        }
    }
}

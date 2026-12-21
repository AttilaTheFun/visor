// Settings' Proxy & MCP Servers section: agent-proxy's entries
// (docs/agent-proxy-host-rules.md). Each is a URL whose host the containers'
// requests get its auth header for, and, marked MCP, a server the agents are
// told of; changed live in the server's proxy, with no restart
// (VisorServer+AgentProxyEntries). One is added by its name, URL, header and
// token's name; one taken out. A token is shown by its name, kept or not,
// never its value: `Visor agent-proxy secret-set <token>` keeps it, from
// standard input.

import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct AgentProxySettingsSection: View {
    var client: VisorAgentServer
    @State private var entries: [AgentProxyEntryInfo] = []
    /// Each entry's url as typed, by name.
    @State private var urls: [String: String] = [:]
    @State private var newName = ""
    @State private var newURL = ""
    @State private var newHeader = ""
    @State private var newToken = ""
    @State private var newMCP = true
    @State private var problem: String?
    /// Why the pass-through would refuse this computer's own sessions' MCP
    /// endpoints (their token and agent-proxy's), one line each.
    @State private var nativeProblems: [String] = []
    @State private var busy = false

    var body: some View {
        Section {
            if entries.isEmpty {
                Text("No entries: the containers' requests go out as they are, and no MCP server but Visor's is listed to the agents.")
                    .font(.caption).foregroundColor(.secondary)
            }
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.name + (entry.mcp ? " (MCP)" : "")).font(.headline)
                    TextField("URL", text: urlBinding(entry))
                        .accessibilityIdentifier("entry-url-\(entry.name)")
                    Text(authLine(entry)).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                    HStack {
                        Toggle("Listed to the agents (MCP)", isOn: Binding(get: { entry.mcp }, set: { mcp in save(entry, mcp: mcp) }))
                            .disabled(busy)
                        Spacer()
                        Button("Save") { save(entry, mcp: entry.mcp) }
                            .disabled(busy || (urls[entry.name] ?? entry.url) == entry.url)
                            .accessibilityIdentifier("entry-save-\(entry.name)")
                        Button("Remove", role: .destructive) { remove(entry.name) }.disabled(busy)
                    }
                }
            }
            VStack(alignment: .leading) {
                HStack {
                    TextField("Name", text: $newName).frame(maxWidth: 120)
                    TextField("http://host:port/path", text: $newURL)
                }
                HStack {
                    TextField("Header (API_KEY)", text: $newHeader)
                    TextField("Token's name (entries/<name>)", text: $newToken)
                    Toggle("MCP", isOn: $newMCP)
                    Button("Add") { add() }.disabled(busy || newName.isEmpty || newURL.isEmpty)
                }
            }
            if let problem {
                Text(problem).font(.caption).foregroundColor(.red).textSelection(.enabled)
            }
            ForEach(nativeProblems, id: \.self) { said in
                Text(said).font(.caption).foregroundColor(.red).textSelection(.enabled)
                    .accessibilityIdentifier("native-mcp-problem")
            }
            Text("A change applies to the next request, with no restart. A token's value: Visor agent-proxy secret-set <token>, from standard input.")
                .font(.caption).foregroundColor(.secondary)
        } header: {
            Text("Proxy & MCP Servers")
        }
        .task { await load() }
    }

    private func authLine(_ entry: AgentProxyEntryInfo) -> String {
        guard let header = entry.header, let token = entry.token else { return "No auth: the host is let through as it is." }
        return "\(header): \(entry.prefix.map { $0 + " " } ?? "")<\(token), \(entry.tokenKept ? "kept" : "not kept")>"
            + (entry.sessionHeader.map { " · \($0): the calling agent" } ?? "") + " · for " + entry.containers.joined(separator: ", ")
    }

    private func urlBinding(_ entry: AgentProxyEntryInfo) -> Binding<String> {
        Binding(get: { urls[entry.name] ?? entry.url }, set: { urls[entry.name] = $0 })
    }

    private func load() async {
        do {
            entries = try await client.agentProxyEntries()
            nativeProblems = (try? await client.nativeMCPProblems()) ?? []
            problem = nil
        } catch {
            problem = "\(error)"
        }
    }

    private func save(_ entry: AgentProxyEntryInfo, mcp: Bool) {
        let url = urls[entry.name] ?? entry.url
        act {
            _ = try await client.setAgentProxyEntry(entry.name, url: url, mcp: mcp)
            urls[entry.name] = nil
        }
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces), url = newURL.trimmingCharacters(in: .whitespaces)
        let header = newHeader.trimmingCharacters(in: .whitespaces), token = newToken.trimmingCharacters(in: .whitespaces)
        act {
            _ = try await client.setAgentProxyEntry(name, url: url, mcp: newMCP, header: header, token: token)
            newName = ""
            newURL = ""
            newHeader = ""
            newToken = ""
        }
    }

    private func remove(_ name: String) {
        act { _ = try await client.removeAgentProxyEntry(name) }
    }

    /// One change, then the entries read again; what went wrong said.
    private func act(_ change: @escaping @MainActor () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await change()
                problem = nil
            } catch {
                problem = "\(error)"
            }
            await load()
        }
    }
}

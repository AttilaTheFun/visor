// Settings' MCP Upstreams section: agent-proxy's MCP upstreams
// (docs/agent-proxy.md), each where it forwards to and where containers
// reach it, changed live in the server's proxy, with no restart
// (VisorServer+AgentProxyUpstreams); one added by its name and url, one
// taken out. Its secret headers are shown by name, each kept or not, never
// a value: `Visor agent-proxy secret-set mcp/<name>/<header>` keeps them.

import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct AgentProxySettingsSection: View {
    var client: VisorAgentServer
    @State private var upstreams: [AgentProxyUpstreamInfo] = []
    /// Each upstream's url and container host as typed, by name.
    @State private var urls: [String: String] = [:]
    @State private var hosts: [String: String] = [:]
    @State private var newName = ""
    @State private var newURL = ""
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        Section {
            if upstreams.isEmpty {
                Text("No MCP upstreams: agent-proxy passes no MCP server on to the sessions.")
                    .font(.caption).foregroundColor(.secondary)
            }
            ForEach(upstreams) { upstream in
                VStack(alignment: .leading, spacing: 6) {
                    Text("/mcp/\(upstream.name)").font(.headline)
                    TextField("URL", text: urlBinding(upstream))
                        .accessibilityIdentifier("upstream-url-\(upstream.name)")
                    TextField("Containers reach it at (optional)", text: hostBinding(upstream))
                    if !upstream.secretHeaders.isEmpty {
                        Text("Secret headers: " + upstream.secretHeaders.map { header in
                            "\(header) (\(upstream.secretsKept.contains(header) ? "kept" : "not kept"))"
                        }.joined(separator: ", "))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    HStack {
                        Button("Save") { save(upstream.name) }
                            .disabled(busy || !changed(upstream))
                            .accessibilityIdentifier("upstream-save-\(upstream.name)")
                        Button("Remove", role: .destructive) { remove(upstream.name) }.disabled(busy)
                    }
                }
            }
            HStack {
                TextField("Name", text: $newName).frame(maxWidth: 120)
                TextField("http://host:port/path", text: $newURL)
                Button("Add") { add() }.disabled(busy || newName.isEmpty || newURL.isEmpty)
            }
            if let problem {
                Text(problem).font(.caption).foregroundColor(.red).textSelection(.enabled)
            }
            Text("A change takes effect at once, with no restart: a call already on its way finishes where it started. "
                 + "Secret headers' values: Visor agent-proxy secret-set mcp/<name>/<header>.")
                .font(.caption).foregroundColor(.secondary)
        } header: {
            Text("MCP Upstreams")
        }
        .task { await load() }
    }

    /// The url as typed, else as it is.
    private func urlBinding(_ upstream: AgentProxyUpstreamInfo) -> Binding<String> {
        Binding(get: { urls[upstream.name] ?? upstream.url }, set: { urls[upstream.name] = $0 })
    }

    /// Where containers reach it as typed, else as it is ("" for none).
    private func hostBinding(_ upstream: AgentProxyUpstreamInfo) -> Binding<String> {
        Binding(get: { hosts[upstream.name] ?? upstream.containerHost ?? "" }, set: { hosts[upstream.name] = $0 })
    }

    private func changed(_ upstream: AgentProxyUpstreamInfo) -> Bool {
        (urls[upstream.name] ?? upstream.url) != upstream.url || (hosts[upstream.name] ?? upstream.containerHost ?? "") != (upstream.containerHost ?? "")
    }

    private func load() async {
        do {
            upstreams = try await client.agentProxyUpstreams()
            problem = nil
        } catch {
            problem = "\(error)"
        }
    }

    private func save(_ name: String) {
        guard let upstream = upstreams.first(where: { $0.name == name }) else { return }
        let url = urls[name] ?? upstream.url
        let host = (hosts[name] ?? upstream.containerHost ?? "").trimmingCharacters(in: .whitespaces)
        act {
            _ = try await client.setAgentProxyUpstream(name, url: url, containerHost: host.isEmpty ? nil : host)
            urls[name] = nil
            hosts[name] = nil
        }
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces), url = newURL.trimmingCharacters(in: .whitespaces)
        act {
            _ = try await client.setAgentProxyUpstream(name, url: url, containerHost: nil)
            newName = ""
            newURL = ""
        }
    }

    private func remove(_ name: String) {
        act { _ = try await client.removeAgentProxyUpstream(name) }
    }

    /// One change, then the upstreams read again; what went wrong said.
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

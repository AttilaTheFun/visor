// Settings' Proxy & MCP Servers section: agent-proxy's entries
// (docs/agent-proxy-host-rules.md). Each is an MCP server the agents are told
// of, or an address the containers' requests get a token for; agents never see
// the token. One is added by its name, address and token, for the places
// chosen; changed live in the server's proxy, with no restart
// (VisorServer+AgentProxyEntries). A token typed here goes straight to this
// Mac's keychain (AgentProxyEntryTokens), and is never shown.

import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct AgentProxySettingsSection: View {
    var client: VisorAgentServer
    @State private var entries: [AgentProxyEntryInfo] = []
    @State private var checks: [String: AgentProxyEntryCheck] = [:]
    @State private var newName = ""
    @State private var newURL = ""
    @State private var newToken = ""
    @State private var newHeader = "Authorization"
    @State private var newPrefix = "Bearer"
    @State private var newMCP = true
    @State private var newReadOnly = false
    @State private var newPaths = ""
    @State private var newPlaces = ["sessions"]
    @State private var problem: String?
    /// Why the pass-through would refuse this computer's own sessions' MCP
    /// endpoints (their token and agent-proxy's), one line each.
    @State private var nativeProblems: [String] = []
    @State private var busy = false
    /// The containers' sessions, by title.
    @State private var sessions: [SessionInfo] = []

    var body: some View {
        Section {
            if entries.isEmpty {
                Text("None: agents have Visor's own tools alone.").font(.caption).foregroundColor(.secondary)
            }
            ForEach(entries) { entry in
                AgentProxyEntryRow(entry: entry, busy: busy, check: checks[entry.name],
                                   sessions: sessions,
                                   nameSessions: { named in act { try await client.setAgentProxyEntry(entry.name, sessions: named) } },
                                   allowThisMac: { act { try await client.allowOwnComputer(agentProxyEntry: entry.name) } },
                                   save: { url, places in
                                       act(checking: entry.name) {
                                           _ = try await client.setAgentProxyEntry(entry.name, url: url, mcp: entry.mcp, containers: places)
                                       }
                                   },
                                   replaceToken: { typed in
                                       act(checking: entry.name) {
                                           if let why = AgentProxyEntryTokens.keep(typed, as: entry.token ?? "") { throw AgentServerError.message(why) }
                                       }
                                   },
                                   askCheck: { act(checking: entry.name) {} },
                                   restartIdle: { act { try await client.restartForAgentProxyEntry(entry.name) } },
                                   remove: { remove(entry) })
            }
            if let problem {
                Text(problem).font(.caption).foregroundColor(.red).textSelection(.enabled).accessibilityIdentifier("entry-problem")
            }
            ForEach(nativeProblems, id: \.self) { said in
                Text(said).font(.caption).foregroundColor(.red).textSelection(.enabled)
                    .accessibilityIdentifier("native-mcp-problem")
            }
        } header: {
            Text("Proxy & MCP Servers")
        } footer: {
            Text("Agents call these servers through Visor, which adds the token: it stays in this Mac's keychain, and agents never see it. "
                 + "Every agent in a place that's switched on can use all that the token allows, unless it's for chosen sessions only. "
                 + "Agents in one container run as the same user, so choosing guards against mistakes; it is no wall between them.")
                .font(.caption).foregroundColor(.secondary)
        }
        .task { await load() }
        Section {
            TextField("Name", text: $newName, prompt: Text("tools")).accessibilityIdentifier("entry-new-name")
            TextField("Address", text: $newURL, prompt: Text(verbatim: "http://127.0.0.1:8000/mcp")).accessibilityIdentifier("entry-new-url")
            SecureField("Token", text: $newToken, prompt: Text(newReadOnly && !newMCP ? "Needed" : "None")).accessibilityIdentifier("entry-new-token")
            AgentProxyEntryPlaces(places: $newPlaces, mcp: newMCP)
            DisclosureGroup("Advanced") {
                TextField("Header the token is sent in", text: $newHeader)
                TextField("Word before the token", text: $newPrefix, prompt: Text("None"))
                Toggle("An MCP server agents are told of", isOn: $newMCP)
                    .onChange(of: newMCP) { if !newMCP { newPlaces.removeAll { $0 == "mac" } } else { newReadOnly = false } }
                if !newMCP {
                    Toggle("Agents may only read there", isOn: $newReadOnly).accessibilityIdentifier("entry-new-read-only")
                    if newReadOnly {
                        TextField("Paths they may read", text: $newPaths, prompt: Text(verbatim: "/files, /pictures"))
                            .accessibilityIdentifier("entry-new-paths")
                        Text("Only these paths, and what's under them. An address on this Mac itself (http://127.0.0.1 and a port) opens to the "
                             + "containers chosen above, for reading alone. This opens nothing else on this Mac.")
                            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Add") { add() }.disabled(busy || newName.isEmpty || newURL.isEmpty || newPlaces.isEmpty)
                    .accessibilityIdentifier("entry-add")
            }
        } header: {
            Text("Add an MCP Server")
        } footer: {
            Text("A session that's already running gets a new server when its agent next starts. A Claude session that started while a server was "
                 + "off needs Restart Agent once it's back; Codex tries again at each turn.")
                .font(.caption).foregroundColor(.secondary)
        }
    }

    /// What went wrong, for a person: the server's own words where it gave some.
    private static func words(_ error: Error) -> String {
        if case AgentServerError.message(let said) = error { said } else { "\(error)" }
    }

    private func load() async {
        do {
            entries = try await client.agentProxyEntries()
            sessions = ((try? await client.sessions()) ?? []).filter { !$0.archived && ($0.placement == .container || $0.adminContainer == true) }
                .sorted { $0.title < $1.title }
            nativeProblems = (try? await client.nativeMCPProblems()) ?? []
        } catch {
            problem = Self.words(error)
        }
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces), url = newURL.trimmingCharacters(in: .whitespaces)
        let header = newHeader.trimmingCharacters(in: .whitespaces), prefix = newPrefix.trimmingCharacters(in: .whitespaces)
        let typed = newToken, mcp = newMCP, places = newPlaces
        let paths = newMCP || !newReadOnly ? nil
            : newPaths.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !entries.contains(where: { $0.name == name }) else {
            problem = "There's a server named \(name) already."
            return
        }
        act(checking: mcp ? name : nil) {
            // The entry first: what can't be one is refused before a token is kept for it.
            let token = AgentProxyEntryTokens.tokenName(name)
            _ = try await client.setAgentProxyEntry(name, url: url, mcp: mcp, header: typed.isEmpty ? nil : header, token: typed.isEmpty ? nil : token,
                                                    prefix: prefix, containers: places, readingPaths: paths)
            if !typed.isEmpty, let why = AgentProxyEntryTokens.keep(typed, as: token) {
                _ = try? await client.removeAgentProxyEntry(name)
                throw AgentServerError.message(why)
            }
            newName = ""
            newURL = ""
            newToken = ""
            newReadOnly = false
            newPaths = ""
            newPlaces = ["sessions"]
        }
    }

    private func remove(_ entry: AgentProxyEntryInfo) {
        act {
            _ = try await client.removeAgentProxyEntry(entry.name)
            AgentProxyEntryTokens.forget(entry: entry.name, token: entry.token)
            checks[entry.name] = nil
        }
    }

    /// One change, then the entries read again, and the MCP server `name`
    /// asked whether it answers; what went wrong said.
    private func act(checking name: String? = nil, _ change: @escaping @MainActor () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await change()
                problem = nil
            } catch {
                problem = Self.words(error)
            }
            await load()
            guard let name, entries.first(where: { $0.name == name })?.mcp == true else { return }
            do {
                checks[name] = try await client.checkAgentProxyEntry(name)
            } catch {
                checks[name] = .fails(Self.words(error))
            }
        }
    }
}

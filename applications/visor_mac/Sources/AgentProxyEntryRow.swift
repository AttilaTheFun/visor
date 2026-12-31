// One of agent-proxy's entries in Settings' Proxy & MCP Servers: its address,
// where it applies, its token (typed anew, never shown), and, for an MCP
// server, whether it answers now.

import SwiftUI
import VisorProtocol

@MainActor
struct AgentProxyEntryRow: View {
    let entry: AgentProxyEntryInfo
    let busy: Bool
    let check: AgentProxyEntryCheck?
    /// The containers' sessions, to choose from.
    let sessions: [SessionInfo]
    let nameSessions: ([String]?) -> Void
    let allowThisMac: () -> Void
    let save: (_ url: String, _ containers: [String]) -> Void
    let replaceToken: (_ typed: String) -> Void
    let askCheck: () -> Void
    let restartIdle: () -> Void
    let remove: () -> Void
    @State private var url: String?
    @State private var typedToken = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(entry.name).font(.headline)
                Text(entry.mcp ? "MCP server" : entry.readOnly ? "Address with a token, reads only" : "Address with a token").font(.caption).foregroundColor(.secondary)
                Spacer()
                if entry.mcp {
                    Button("Check") { askCheck() }.disabled(busy).accessibilityIdentifier("entry-check-\(entry.name)")
                }
                Button("Remove", role: .destructive) { remove() }.disabled(busy).accessibilityIdentifier("entry-remove-\(entry.name)")
            }
            if let check {
                Text(check.words).font(.caption).foregroundColor(failed ? .red : .green).textSelection(.enabled)
                    .accessibilityIdentifier("entry-check-said-\(entry.name)")
            }
            if entry.idleWithout + entry.workingWithout > 0 {
                HStack {
                    Text(without).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("entry-without-\(entry.name)")
                    Spacer()
                    if entry.idleWithout > 0 {
                        Button(entry.idleWithout == 1 ? "Restart Idle Session" : "Restart \(entry.idleWithout) Idle Sessions") { restartIdle() }
                            .disabled(busy).accessibilityIdentifier("entry-restart-\(entry.name)")
                    }
                }
            }
            HStack {
                TextField("Address", text: Binding(get: { url ?? entry.url }, set: { url = $0 }))
                    .accessibilityIdentifier("entry-url-\(entry.name)")
                if let url, url != entry.url {
                    Button("Save") {
                        save(url.trimmingCharacters(in: .whitespaces), entry.containers)
                        self.url = nil
                    }
                    .disabled(busy).accessibilityIdentifier("entry-save-\(entry.name)")
                }
            }
            if entry.elsewhereOnly {
                HStack {
                    Text("Added by an admin session: its calls never reach this Mac itself.").font(.caption).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Allow This Mac") { allowThisMac() }.disabled(busy).accessibilityIdentifier("entry-allow-this-mac-\(entry.name)")
                }
            }
            if let opens = entry.opens {
                Text(opens).font(.caption).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .accessibilityIdentifier("entry-opens-\(entry.name)")
            }
            if let header = entry.header, entry.token != nil {
                Text(entry.tokenKept ? "Its token is in this Mac's keychain, sent as \(header)." : "No token is kept for it: its requests are refused.")
                    .font(.caption).foregroundColor(entry.tokenKept ? .secondary : .red)
                HStack {
                    SecureField("Token", text: $typedToken, prompt: Text(entry.tokenKept ? "Paste a new one to replace it" : "Paste its token"))
                        .onSubmit { keepToken() }
                        .accessibilityIdentifier("entry-token-\(entry.name)")
                    Button("Save Token") { keepToken() }.disabled(busy || typedToken.isEmpty)
                }
            } else {
                Text("No token: the address is let through as it is.").font(.caption).foregroundColor(.secondary)
            }
            AgentProxyEntryPlaces(places: Binding(get: { entry.containers }, set: { places in
                // One place at least: Remove takes it away everywhere.
                if !places.isEmpty { save(entry.url, places) }
            }), mcp: entry.mcp)
            .disabled(busy)
            // A list is the containers' alone: those of this Mac itself aren't told apart there.
            if entry.mcp, entry.sessions != nil || !entry.containers.contains("mac") {
                AgentProxyEntrySessions(name: entry.name, listed: entry.sessions, offered: sessions, set: nameSessions).disabled(busy)
            }
        }
    }

    /// Who doesn't have it yet.
    private var without: String {
        let all = entry.idleWithout + entry.workingWithout
        let first = all == 1 ? "1 running session started before this server was added, and doesn't have it yet."
            : "\(all) running sessions started before this server was added, and don't have it yet."
        return entry.workingWithout == 0 ? first : first + " \(entry.workingWithout) of them \(entry.workingWithout == 1 ? "is" : "are") at work: "
            + "Restart Agent there once done."
    }

    private var failed: Bool {
        if case .fails = check { true } else { false }
    }

    private func keepToken() {
        guard !busy, !typedToken.isEmpty else { return }
        replaceToken(typedToken)
        typedToken = ""
    }
}

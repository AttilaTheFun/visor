// A computer's admin sessions, from its page in Settings (docs/containers.md,
// "Admin sessions"): the sessions in its admin container (who moved each in,
// since when, until when), each with Move Out; those moved out lately; and
// the trail (`GET /api/admin-sessions`): every move in and out, and each
// time that ran out, with who or what did it. Sessions are moved in from
// Migrate… in the session's menu.

import Foundation
import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct AdminSessionsView: View {
    var host: AgentServerConnection
    @Environment(\.dismiss) private var dismiss
    @State private var sessions: AdminSessions?
    @State private var problem: String?

    var body: some View {
        NavigationStack { form }
    }

    private var form: some View {
        Form {
            if let problem {
                Section { Text(problem).foregroundColor(.red).accessibilityIdentifier("admin-sessions-problem") }
            }
            if let sessions {
                let inside = sessions.placements.filter(\.isActive)
                Section {
                    if inside.isEmpty {
                        Text("No session is in the admin container.").foregroundColor(.secondary)
                    }
                    ForEach(inside, id: \.id) { placement in row(placement) }
                } header: {
                    Text("In the Admin Container")
                } footer: {
                    Text("There, a session's GitHub and Nimbus calls act with your rights. Move a session in from Migrate… in its menu; "
                         + "Move Out takes it out at once.\n\nMay Administer Visor lets its agent restart other sessions' idle agents and "
                         + "change their names, models, efforts and archived state, never those of another admin session. The agent has the "
                         + "tools once it has started again; turned off, they're refused at once. Agents in the admin container run as the "
                         + "same user, so this guards against mistakes; it is no wall between them.")
                }
                let out = sessions.placements.filter { !$0.isActive }
                if !out.isEmpty {
                    Section("Moved Out") {
                        ForEach(out, id: \.id) { placement in row(placement) }
                    }
                }
                if let github = sessions.github {
                    Section {
                        Text(Self.github(github)).foregroundColor(github.acting ? .primary : .secondary)
                            .accessibilityIdentifier("admin-sessions-github")
                        ForEach(Array(sessions.githubWrites.prefix(20).enumerated()), id: \.offset) { _, entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.detail).font(.callout).lineLimit(3)
                                Text("\(Self.time(entry.at)), with \(entry.title) in the admin container")
                                    .font(.caption).foregroundColor(.secondary).lineLimit(2)
                            }
                        }
                    } header: {
                        Text("GitHub as You")
                    } footer: {
                        Text("Each write the admin container makes to GitHub (a push, a merge, a comment, any change) is listed here, "
                             + "with the sessions in it then. Reads aren't.")
                    }
                }
                if let nimbus = sessions.nimbus {
                    Section {
                        Text(nimbus.acting ? "The admin container's agents call Nimbus with its admin key."
                             : "The admin container has no Nimbus admin key: \(nimbus.said).")
                            .foregroundColor(nimbus.acting ? .primary : .secondary)
                            .accessibilityIdentifier("admin-sessions-nimbus")
                        ForEach(Array(sessions.nimbusCalls.prefix(20).enumerated()), id: \.offset) { _, entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.detail).font(.callout).lineLimit(3)
                                Text("\(Self.time(entry.at)), by \(entry.title)").font(.caption).foregroundColor(.secondary).lineLimit(2)
                            }
                        }
                    } header: {
                        Text("Nimbus as Admin")
                    } footer: {
                        Text("Each tool an admin session calls with the Nimbus admin key is listed here, by name, never with what it was given.")
                    }
                }
                if !sessions.toolCalls.isEmpty {
                    Section {
                        ForEach(Array(sessions.toolCalls.prefix(20).enumerated()), id: \.offset) { _, entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.detail).font(.callout).lineLimit(3)
                                Text("\(Self.time(entry.at)), by \(entry.title)").font(.caption).foregroundColor(.secondary).lineLimit(2)
                            }
                        }
                    } header: {
                        Text("Tool Servers")
                    } footer: {
                        Text("Each tool an admin session calls on an MCP server that is for the admin container alone is listed here, "
                             + "by name and with what came of it, never with what it was given.")
                    }
                }
                Section("Trail") {
                    let trail = sessions.audit.filter { ![.githubWrite, .nimbusCall, .toolCall].contains($0.event) }
                    if trail.isEmpty { Text("Nothing yet.").foregroundColor(.secondary) }
                    ForEach(Array(trail.reversed().enumerated()), id: \.offset) { _, entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(Self.event(entry.event)) · \(entry.title)").font(.callout)
                            Text("\(Self.time(entry.at)), by \(entry.by)" + (entry.detail.isEmpty ? "" : ": \(entry.detail)"))
                                .font(.caption).foregroundColor(.secondary).lineLimit(3)
                        }
                    }
                }
            } else if problem == nil {
                Section { ProgressView() }
            }
        }
        // A sheet on the Mac doesn't take its form's look from the page that opens it.
        .insetGroupedForm()
        .navigationTitle("Admin Sessions")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Refresh") { Task { await load() } }.accessibilityIdentifier("admin-sessions-refresh")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }.accessibilityIdentifier("admin-sessions-done")
            }
        }
        .task { await load() }
    }

    @ViewBuilder private func row(_ placement: AdminPlacement) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(placement.title.isEmpty ? placement.session : placement.title).font(.callout.weight(.semibold))
                Spacer()
                Text(Self.state(placement)).font(.caption).foregroundColor(placement.isActive ? .orange : .secondary)
            }
            Text("Moved in by \(placement.movedBy), \(Self.time(placement.at))" + (placement.endedBy.map { "; out by \($0)" } ?? ""))
                .font(.caption).foregroundColor(.secondary).lineLimit(2)
            if placement.isActive {
                Toggle("May Administer Visor", isOn: Binding(get: { placement.mayAdminister == true },
                                                             set: { on in Task { await administer(placement.session, on) } }))
                    .font(.callout)
                    .accessibilityIdentifier("admin-session-administers-\(placement.session)")
                HStack {
                    Button("Move Out", role: .destructive) {
                        host.moveOutOfAdmin(placement.session)
                        Task {
                            try? await Task.sleep(for: .seconds(1))
                            await load()
                        }
                    }
                    .accessibilityIdentifier("admin-session-move-out-\(placement.session)")
                    Spacer()
                }
                .buttonStyle(.borderless)
            }
        }
        .accessibilityIdentifier("admin-session-\(placement.id)")
    }

    /// The switch set, and shown as the server has it; what it refused is said.
    private func administer(_ session: String, _ on: Bool) async {
        do {
            try await host.setMayAdminister(session, on)
            await load()
        } catch {
            await load()
            if case AgentServerError.unsupported = error {
                problem = "This computer's Visor is older than 0.117: no session may administer it."
            } else {
                problem = VisorAgentServer.problem(error)
            }
        }
    }

    private func load() async {
        do {
            sessions = try await host.adminSessions()
            problem = nil
        } catch AgentServerError.unsupported {
            problem = "This computer's Visor is older than 0.80: it has no admin sessions."
        } catch {
            problem = VisorAgentServer.problem(error)
        }
    }

    static func state(_ placement: AdminPlacement) -> String {
        guard placement.isActive else { return "Moved out" }
        guard let until = placement.until else { return "Until moved out" }
        let left = until - Date().timeIntervalSince1970
        guard left > 30 else { return "Moving out now" }
        let minutes = Int((left / 60).rounded(.up))
        return minutes < 60 ? "\(minutes) min left" : "\(minutes / 60) h \(minutes % 60) min left"
    }

    static func event(_ event: AdminAuditEntry.Event) -> String {
        switch event {
        case .movedIn: "Moved into the admin container"
        case .movedOut: "Moved out of the admin container"
        case .expired: "Its time ran out"
        case .requested: "Asked"
        case .approved: "Approved"
        case .denied: "Denied"
        case .revoked: "Revoked"
        case .withdrawn: "Withdrawn"
        case .githubWrite: "GitHub as you"
        case .nimbusCall: "Nimbus as admin"
        case .toolCall: "A tool server's tool"
        case .macApp: "An app of this computer's"
        case .administers: "May administer Visor"
        case .visorTool: "Visor administered"
        case .file: "A file with a message"
        }
    }

    /// Who the admin container's GitHub acts as, or why it can't.
    static func github(_ standing: OwnerGitHubStanding) -> String {
        guard standing.acting else { return "The admin container has no GitHub: \(standing.said)." }
        let who = "The admin container acts on GitHub as " + (standing.login.map { "@\($0)" } ?? "you")
        guard let credential = standing.credential else { return who + " (repo, workflow)." }
        guard let until = standing.until else { return who + ", with your sign-in in Shireworks (\(credential))." }
        return who + ", with a \(credential) that ends on \(until)."
    }

    /// When, as the rest of Settings says it: "2 hr ago".
    static func time(_ seconds: Double) -> String { UsageWords.ago(Date().timeIntervalSince1970 - seconds) }
}

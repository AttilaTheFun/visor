// A computer's admin sessions, from its page in Settings (docs/containers.md,
// "Admin sessions"): the requests pending and approved, each with its
// session, why, and how long, with Deny or Revoke; those ended lately; and
// the trail (`GET /api/admin-sessions`): every request, answer, move into
// and out of the admin container, and end, with who or what did it.
// Approving comes in a later release (an approver's key).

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
    @State private var working = false

    var body: some View {
        NavigationStack { form }
    }

    private var form: some View {
        Form {
            if let problem {
                Section { Text(problem).foregroundColor(.red).accessibilityIdentifier("admin-sessions-problem") }
            }
            if let sessions {
                let active = sessions.requests.filter(\.isActive)
                Section {
                    if active.isEmpty {
                        Text("No session asks for admin rights or has them.").foregroundColor(.secondary)
                    }
                    ForEach(active, id: \.id) { request in row(request) }
                } header: {
                    Text("Now")
                } footer: {
                    Text("An approved session runs in this computer's admin container, where GitHub and Nimbus calls act with your rights. "
                         + "Revoke takes it out at once. Approving from Visor comes in a later release.")
                }
                let ended = sessions.requests.filter { !$0.isActive }
                if !ended.isEmpty {
                    Section("Ended") {
                        ForEach(ended, id: \.id) { request in row(request) }
                    }
                }
                Section("Trail") {
                    if sessions.audit.isEmpty { Text("Nothing yet.").foregroundColor(.secondary) }
                    ForEach(Array(sessions.audit.reversed().enumerated()), id: \.offset) { _, entry in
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

    @ViewBuilder private func row(_ request: AdminRequest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(request.title.isEmpty ? request.session : request.title).font(.callout.weight(.semibold))
                Spacer()
                Text(Self.state(request)).font(.caption).foregroundColor(request.state == .approved ? .orange : .secondary)
            }
            Text(request.reason).font(.caption).lineLimit(3)
            if request.isActive {
                HStack {
                    if request.state == .pending {
                        Button("Deny", role: .destructive) { end(request, deny: true) }.disabled(working)
                    } else {
                        Button("Revoke", role: .destructive) { end(request, deny: false) }.disabled(working)
                    }
                    Spacer()
                }
                .buttonStyle(.borderless)
            }
        }
        .accessibilityIdentifier("admin-session-\(request.id)")
    }

    private func load() async {
        do {
            sessions = try await host.adminSessions()
            problem = nil
        } catch AgentServerError.unsupported {
            problem = "This computer's Visor is older than 0.79: it has no admin sessions."
        } catch {
            problem = VisorAgentServer.problem(error)
        }
    }

    private func end(_ request: AdminRequest, deny: Bool) {
        working = true
        Task {
            do {
                try await host.endAdminRequest(request.id, deny: deny)
                await load()
            } catch {
                problem = VisorAgentServer.problem(error)
            }
            working = false
        }
    }

    static func state(_ request: AdminRequest) -> String {
        switch request.state {
        case .pending: "Asks" + (request.minutes.map { ", \(AdminRequestBanner.duration(minutes: $0))" } ?? "")
        case .approved:
            request.until.map { AdminRequestBanner.left($0 - Date().timeIntervalSince1970) } ?? "Until revoked"
        case .denied: "Denied"
        case .revoked: "Revoked"
        case .expired: "Expired"
        case .withdrawn: "Withdrawn"
        }
    }

    static func event(_ event: AdminAuditEntry.Event) -> String {
        switch event {
        case .requested: "Asked"
        case .approved: "Approved"
        case .denied: "Denied"
        case .revoked: "Revoked"
        case .expired: "Expired"
        case .withdrawn: "Withdrawn"
        case .movedIn: "Into the admin container"
        case .movedOut: "Out of the admin container"
        }
    }

    static func time(_ seconds: Double) -> String {
        let format = DateFormatter()
        format.dateStyle = .medium
        format.timeStyle = .short
        return format.string(from: Date(timeIntervalSince1970: seconds))
    }
}

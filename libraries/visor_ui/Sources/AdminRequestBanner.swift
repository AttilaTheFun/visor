// A session's admin request, over its screen (docs/containers.md, "Admin
// sessions"): pending, with why its agent asks and for how long, Deny, and
// Approve (not yet: approving is the owner's alone, with an approver's key,
// which comes in a later release); approved, with who approved it, the
// time left (or "until revoked"), and Revoke, which takes the session out of
// the admin container at once. The request is the session's info's
// (`adminRequest`), so every client shows the same.

import Foundation
import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct AdminRequestBanner: View {
    var request: AdminRequest
    var host: AgentServerConnection
    @State private var working = false
    @State private var problem: String?
    /// Now, ticked each half minute while shown, for the time left.
    @State private var now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: request.state == .approved ? "lock.open.fill" : "lock.shield")
                    .foregroundColor(request.state == .approved ? .orange : .accentColor)
                Text(headline).font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("admin-request-state")
            }
            Text(request.reason).font(.callout).lineLimit(4)
                .accessibilityIdentifier("admin-request-reason")
            Text(detail).font(.caption).foregroundColor(.secondary)
                .accessibilityIdentifier("admin-request-detail")
            HStack {
                if request.state == .pending {
                    Button("Deny", role: .destructive) { end(deny: true) }
                        .disabled(working)
                        .accessibilityIdentifier("admin-request-deny")
                    Spacer()
                    // Approving needs an approver's key: not in this release.
                    Button("Approve") {}
                        .disabled(true)
                        .accessibilityIdentifier("admin-request-approve")
                } else {
                    Spacer()
                    Button("Revoke", role: .destructive) { end(deny: false) }
                        .disabled(working)
                        .accessibilityIdentifier("admin-request-revoke")
                }
            }
            .buttonStyle(.bordered)
            if request.state == .pending {
                Text("Approving from Visor comes in a later release.").font(.caption2).foregroundColor(.secondary)
            }
            if let problem { Text(problem).font(.caption).foregroundColor(.red) }
        }
        .padding(10)
        .frame(maxWidth: 520, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.12)))
        .padding(.horizontal, 12)
        .task(id: request.id) {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var headline: String {
        request.state == .approved ? "Admin rights" : "Asks for admin rights"
    }

    /// How long it asks for, or how long it has left and who approved it.
    private var detail: String {
        if request.state == .approved {
            let by = request.decidedBy.map { "Approved by \($0)" } ?? "Approved"
            guard let until = request.until else { return by + ", until revoked." }
            return by + ", " + Self.left(until - now.timeIntervalSince1970) + "."
        }
        let asked = request.minutes.map { "For \(Self.duration(minutes: $0))" } ?? "Until revoked"
        return asked + ", asked " + Self.ago(now.timeIntervalSince1970 - request.asked) + "."
    }

    private func end(deny: Bool) {
        working = true
        Task {
            do {
                try await host.endAdminRequest(request.id, deny: deny)
                problem = nil
            } catch {
                problem = VisorAgentServer.problem(error)
            }
            working = false
        }
    }

    /// "12 minutes left", "1 h 5 min left", "ending now".
    static func left(_ seconds: Double) -> String {
        guard seconds > 30 else { return "ending now" }
        return duration(minutes: Int((seconds / 60).rounded(.up))) + " left"
    }

    /// "45 minutes", "1 h 30 min", "8 h", "2 days 3 h".
    static func duration(minutes: Int) -> String {
        if minutes < 60 { return minutes == 1 ? "1 minute" : "\(minutes) minutes" }
        let hours = minutes / 60, rest = minutes % 60
        if hours < 24 { return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min" }
        let days = hours / 24, hoursLeft = hours % 24
        return (days == 1 ? "1 day" : "\(days) days") + (hoursLeft == 0 ? "" : " \(hoursLeft) h")
    }

    /// "just now", "5 minutes ago", "2 h ago".
    static func ago(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "just now" }
        return duration(minutes: minutes) + " ago"
    }
}

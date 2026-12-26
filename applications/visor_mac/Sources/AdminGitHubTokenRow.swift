// Settings › Admin Container's GitHub: which of the owner's credentials the
// admin container acts with, and a personal access token pasted or removed
// (OwnerGitHub, PersonalGitHubToken). On this Mac alone: it goes straight
// to the keychain, over no API, so no other device can send or read one.

import SwiftUI
import VisorAgentProxyHost
import VisorProtocol

@MainActor
struct AdminGitHubTokenRow: View {
    @State private var standing: OwnerGitHubStanding?
    @State private var pasted = ""
    /// Shown once GitHub has named no end for the token.
    @State private var asksEnd = false
    @State private var end = Calendar.current.date(byAdding: .day, value: 90, to: Date()) ?? Date()
    @State private var problem: String?
    @State private var busy = false

    /// Whether a personal token is kept, ended or not.
    private var personal: Bool { standing?.credential == PersonalGitHubToken.name }

    var body: some View {
        VStack(alignment: .leading) {
            HStack(alignment: .firstTextBaseline) {
                Text(words).fixedSize(horizontal: false, vertical: true).foregroundColor(standing?.acting == false ? .red : .primary)
                    .accessibilityIdentifier("admin-github-credential")
                Spacer()
                if personal {
                    Button("Remove") { remove() }.disabled(busy).accessibilityIdentifier("admin-github-token-remove")
                }
            }
            HStack {
                SecureField("Personal access token", text: $pasted, prompt: Text(personal ? "Paste a new one to replace it" : "Classic: repo, workflow"))
                    .onSubmit { save() }
                    .accessibilityIdentifier("admin-github-token")
                Button("Save") { save() }.disabled(busy || pasted.isEmpty).accessibilityIdentifier("admin-github-token-save")
            }
            if asksEnd {
                DatePicker("It ends on", selection: $end, in: Date()..., displayedComponents: .date)
            }
            if let problem { Text(problem).font(.caption).foregroundColor(.red).accessibilityIdentifier("admin-github-token-problem") }
            Text("Optional. With one, everything the admin container does on GitHub uses it instead of your Shireworks sign-in, also in "
                 + "projects that don't allow Shireworks. It stays in this Mac's keychain; agents never see it. Once it ends, GitHub is "
                 + "refused there until you replace or remove it.")
                .font(.caption).foregroundColor(.secondary)
        }
        .task {
            while !Task.isCancelled {
                standing = await OwnerGitHub.standing()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var words: String {
        guard let standing else { return "GitHub" }
        guard standing.acting else { return "GitHub: " + standing.said }
        let who = standing.login.map { "@\($0)" } ?? "you"
        guard personal, let until = standing.until else { return "GitHub: as \(who), with your Shireworks sign-in" }
        return "GitHub: as \(who), with a personal token that ends on \(until)"
    }

    private func save() {
        guard !busy, !pasted.isEmpty else { return }
        busy = true
        let token = pasted, end = asksEnd ? end : nil
        Task {
            do throws(PersonalGitHubToken.Refusal) {
                try await OwnerGitHub.keepPersonal(token, end: end)
                pasted = ""
                asksEnd = false
                problem = nil
            } catch {
                problem = error.description
                asksEnd = error.asksEnd || asksEnd
                // Kept in the field only to be saved again with its end.
                if !asksEnd { pasted = "" }
            }
            standing = await OwnerGitHub.standing()
            busy = false
        }
    }

    private func remove() {
        busy = true
        problem = OwnerGitHub.removePersonal() ? nil : "The keychain didn't remove the token."
        Task {
            standing = await OwnerGitHub.standing()
            busy = false
        }
    }
}

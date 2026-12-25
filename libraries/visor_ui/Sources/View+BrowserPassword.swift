import SwiftUI
import VisorClient
import VisorServices

extension View {
    /// In a browser, asks for a computer's password when it wants one: none
    /// is kept there, so each time the page opens.
    @MainActor func asksForBrowserPassword(_ store: VisorStore) -> some View {
        modifier(BrowserPassword(store: store))
    }
}

@MainActor
struct BrowserPassword: ViewModifier {
    /// Said wherever a password is typed in a browser.
    static let note = "Visor doesn't keep it in this browser. If the browser offers to save it, choose not to."
    let store: VisorStore
    @State private var password = ""
    /// The computers it was put off for, until the page opens again.
    @State private var putOff: Set<String> = []
    /// Those a password was given for: asked again, it wasn't taken, or no longer is.
    @State private var tried: Set<String> = []

    private var asking: AgentServerConnection? {
        guard VisorHost.inBrowser, !store.addingServer else { return nil }
        return store.servers.first { $0.state.wantsAuthentication && !putOff.contains($0.id) }
    }

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { asking != nil }, set: { if !$0 { putOffAsking() } })) {
            // A sheet, not an alert: a browser saw no click on an alert's
            // field before Isomer 0.77.
            NavigationStack {
                Form {
                    Section {
                        TitledField(title: "Password") {
                            PasswordField("Password", text: $password)
                                .accessibilityIdentifier("password")
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: 6) {
                            if wasTried { Text("The computer doesn't accept that password.") }
                            Text("Sent to \(addresses)")
                            Text(BrowserPassword.note)
                        }
                    }
                    Section {
                        Button("Sign In", action: signIn)
                            .disabled(password.isEmpty)
                            .accessibilityIdentifier("sign-in")
                    }
                }
                .insetGroupedForm()
                .onSubmit(signIn)
                .navigationTitle("Password for \(name)")
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Not Now", action: putOffAsking) }
                }
            }
        }
    }

    private var wasTried: Bool { asking.map { tried.contains($0.id) } ?? false }

    private func putOffAsking() {
        if let host = asking { putOff.insert(host.id) }
        password = ""
    }

    private func signIn() {
        guard let host = asking, !password.isEmpty else { return }
        let typed = password
        password = ""
        tried.insert(host.id)
        host.update { $0.secret = typed }
        host.connect()
    }

    /// Where the password goes, always said: a browser's pages of one host
    /// share what it keeps, so another of them could change a computer's
    /// address and leave its name.
    private var addresses: String { asking?.pathsToTry().joined(separator: " or ") ?? "" }

    private var name: String {
        guard let record = asking?.record else { return "" }
        return record.name.isEmpty ? record.address : record.name
    }
}

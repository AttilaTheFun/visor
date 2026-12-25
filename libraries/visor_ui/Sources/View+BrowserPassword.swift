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
    @State private var ask = BrowserPasswordAsk()

    /// The computers, as they stand: none but in a browser, or while one is being added.
    private var computers: [BrowserPasswordAsk.Computer] {
        guard VisorHost.inBrowser, !store.addingServer else { return [] }
        return store.servers.map {
            .init(id: $0.id, name: $0.record.name.isEmpty ? $0.record.address : $0.record.name,
                  addresses: $0.pathsToTry(), asks: $0.state.wantsAuthentication)
        }
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: computers, initial: true) { _, now in ask.follow(now) }
            .sheet(isPresented: Binding(get: { ask.asked != nil }, set: { if !$0 { ask.notNow(computers) } })) {
                // A sheet, not an alert: a browser saw no click on an alert's
                // field before Isomer 0.77.
                NavigationStack {
                    Form {
                        Section {
                            TitledField(title: "Password") {
                                PasswordField("Password", text: typed(turn: ask.turn))
                                    .id(ask.turn)
                                    .accessibilityIdentifier("password")
                            }
                        } footer: {
                            VStack(alignment: .leading, spacing: 6) {
                                if ask.refused { Text("The computer doesn't accept that password.") }
                                // Where the password goes, always said: a browser's
                                // pages of one host share what it keeps, so another
                                // of them could change a computer's address and
                                // leave its name.
                                Text("Sent to \(ask.asked?.addresses.joined(separator: " or ") ?? "")")
                                Text(BrowserPassword.note)
                            }
                        }
                        Section {
                            Button("Sign In", action: signIn)
                                .disabled(ask.typed.isEmpty)
                                .accessibilityIdentifier("sign-in")
                        }
                    }
                    .insetGroupedForm()
                    .onSubmit(signIn)
                    .navigationTitle("Password for \(ask.asked?.name ?? "")")
                    .toolbarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Not Now") { ask.notNow(computers) } }
                    }
                }
            }
    }

    private func typed(turn: Int) -> Binding<String> {
        Binding(get: { ask.typed }, set: { ask.type($0, turn: turn) })
    }

    private func signIn() {
        guard let (id, password) = ask.signIn(computers), let host = store.servers.first(where: { $0.id == id }) else { return }
        host.update { $0.secret = password }
        host.connect()
        ask.follow(computers)
    }
}

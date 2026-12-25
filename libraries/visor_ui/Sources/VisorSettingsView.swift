// Visor's Settings, the app's own (Logan, 9 Nov 2026: every standalone app
// has one, from a Settings button in the navigation bar, and no tab bar):
// the computers, each one's settings a page of its own; the accounts, the
// fork's and each Runner's; this device's notifications and appearance
// (VisorPreferences); its voice input's models (VoiceSettingsSection); About; and, where the host can
// (VisorHost.forgetEverything), Forget Everything. The window's one trailing pane
// (VisorRootView, TrailingPane) shows it beside the detail in two columns
// and as a sheet in one; the Mac's server keeps its own settings in the
// menu bar app.

import NavigationUI
import SwiftUI
import VisorClient
import VisorProtocol
import VisorServices

@MainActor
struct VisorSettingsView: View {
    @Environment(VisorStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// This device's notifications and appearance.
    @Bindable private var preferences = VisorPreferences.shared
    /// The computer whose page is open, by its id (a sign-in link opens one).
    @Binding var computer: String?
    /// Forget Everything is asked to be confirmed.
    @State private var forgetting = false

    /// Whether Settings is in a sheet, its stack the sheet's (a phone's
    /// pane, the onboarding's): there a computer's page is pushed. Beside
    /// the detail (an inspector) it is not: a push from an inspector on the
    /// split view's detail column went to the detail column's stack, the
    /// computer's page over the session (10 Nov), so
    /// there the page takes Settings' place, with a way back.
    var inSheet = false

    var body: some View {
        if inSheet || sizeClass == .compact {
            list.navigationDestination(item: $computer) { id in page(id) }
        } else {
            NavigationStack {
                if let id = computer {
                    page(id)
                        .toolbar {
                            ToolbarItem(placement: .navigation) {
                                Button { computer = nil } label: { Label("Settings", systemImage: "chevron.backward") }
                                    .accessibilityIdentifier("settings-back")
                            }
                        }
                } else {
                    list
                }
            }
        }
    }

    /// A computer's page: its settings, and forgetting it.
    @ViewBuilder private func page(_ id: String) -> some View {
        if let host = store.server(for: id) {
            ComputerSettingsView(host: host, forget: {
                computer = nil
                store.remove(host)
            })
        }
    }

    /// Whether this device is told anything, by every computer: each is
    /// told when it changes, and sends this device no push while it's off.
    /// Which kinds each session tells is its own, in its details.
    private var notifications: some View {
        Section {
            Toggle("Notifications", isOn: Binding(get: { preferences.notificationsOn }, set: { preferences.setNotificationsOn($0) }))
                .accessibilityIdentifier("settings-notifications")
        } footer: {
            Text("Off: this device is told nothing, by any computer. Each session's details choose what it tells.")
        }
    }

    private var appearance: some View {
        Section {
            Picker("Appearance", selection: $preferences.appearance) {
                ForEach(VisorAppearance.allCases, id: \.self) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings-appearance")
        } header: {
            Text("Appearance")
        }
    }

    private var list: some View {
        Form {
            Section {
                ForEach(store.servers) { host in
                    Button { computer = host.id } label: {
                        HStack {
                            Text(host.record.name.isEmpty ? host.record.address : host.record.name)
                            Spacer()
                            Text(host.state.label).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings-computer-" + host.record.name)
                }
                Button { store.addingServer = true } label: {
                    Label(AgentServerProviderUIs.addTitle + "…", systemImage: "plus")
                }
                .accessibilityIdentifier("settings-add-computer")
            } header: {
                Text("Computers")
            }
            if let account = VisorAccounts.current { AccountSection(account: account) }
            notifications
            appearance
            // A browser runs no speech model.
            if !VisorHost.inBrowser { VoiceSettingsSection() }
            Section {
                LabeledContent("Visor", value: VisorHost.appVersion.isEmpty ? "Development build" : VisorHost.appVersion)
            } header: {
                Text("About")
            }
            if VisorHost.inBrowser { BrowserSection() }
            if let forget = VisorHost.forgetEverything { forgetEverything(forget) }
        }
        .navigationTitle("Settings")
    }

    /// Forgetting all this app keeps, where its host can: its computers,
    /// their passwords and keys, and its settings, then it quits. Asked
    /// first.
    private func forgetEverything(_ forget: @escaping @MainActor () -> Void) -> some View {
        Section {
            Button("Forget Everything…", role: .destructive) { forgetting = true }
                .accessibilityIdentifier("settings-forget-everything")
                .confirmationDialog("Forget everything?", isPresented: $forgetting, titleVisibility: .visible) {
                    Button("Forget Everything and Quit", role: .destructive) { forget() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Every computer, its password and this device's key leave this app, with its settings and the messages it keeps, and it quits. The sessions stay on the computers.")
                }
        } footer: {
            Text("To remove the app as well, move it to the Trash once it has quit.")
        }
    }
}

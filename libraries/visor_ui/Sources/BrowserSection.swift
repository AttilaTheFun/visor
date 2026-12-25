import SwiftUI
import VisorClient

/// Settings, in a browser: whether messages are kept there, and removing all
/// Visor keeps there.
@MainActor
struct BrowserSection: View {
    @Bindable private var preferences = VisorPreferences.shared
    @State private var removing = false

    var body: some View {
        Section {
            Toggle("Keep Messages in This Browser", isOn: $preferences.keepsMessages)
                .accessibilityIdentifier("settings-keep-messages")
            Button("Remove Visor's Data from This Browser…", role: .destructive) { removing = true }
                .accessibilityIdentifier("settings-remove-data")
                .confirmationDialog("Remove Visor's data from this browser?", isPresented: $removing, titleVisibility: .visible) {
                    Button("Remove", role: .destructive) { preferences.removeFromBrowser() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your computers, messages and choices leave this browser. The sessions stay on the computers.")
                }
        } header: {
            Text("This Browser")
        } footer: {
            Text("On: messages and drafts stay in this browser from the next time you open Visor, where other apps on this site could read them. Off: they're removed, and Visor opens again. Passwords are never kept.")
        }
    }
}

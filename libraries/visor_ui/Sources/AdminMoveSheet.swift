// How long a session moved into its computer's admin container stays
// there, asked after Migrate…'s own place for it. A sheet, whose list
// scrolls: an alert with a button for each choice can leave some out.

import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct AdminMoveSheet: View {
    let target: SessionTarget
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(AdminStay.allCases, id: \.self) { stay in
                        Button {
                            target.host.moveIntoAdmin(target.session.id, hours: stay.hours)
                            dismiss()
                        } label: {
                            Text(stay.title).rowLabel()
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("admin-stay-\(stay.rawValue)")
                    }
                } header: {
                    Text("Move “\(target.session.title)”").noHeaderCase()
                } footer: {
                    Text("There, its GitHub and Nimbus calls act with your rights. Ask it to check with you before each admin action. "
                         + "After the hours it moves back by itself.")
                }
            }
            .insetGroupedForm()
            .navigationTitle("Admin Container")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("admin-move-cancel")
                }
            }
        }
        .presentationDetentsMediumLarge()
    }
}

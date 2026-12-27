// Migrate…: where a session can go (MigratePlaces), each place a row, then
// what the place chosen asks next, in the same sheet: how long, for the
// admin container (AdminMoveSheet), or the move to another computer
// (MigrationSheet). A sheet, whose list scrolls: a Mac's alert shows its
// first three buttons and no more, Cancel left out too.

import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct MigratePlacesSheet: View {
    let target: SessionTarget
    let places: MigratePlaces
    /// Opens the session where it moved: the computer's id, and its own there.
    let open: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var askingStay = false
    @State private var migration: SessionMigration?

    var body: some View {
        if let migration {
            MigrationSheet(migration: migration) { open(migration.to.id, $0) }
        } else if askingStay {
            AdminMoveSheet(target: target)
        } else {
            choices
        }
    }

    private var choices: some View {
        NavigationStack {
            Form {
                Section {
                    if places.back {
                        row(places.name, id: "back") {
                            target.host.moveBack(target.session.id)
                            dismiss()
                        }
                    }
                    if places.intoContainer {
                        row(places.containerName, id: "container") {
                            target.host.moveToContainer(target.session.id)
                            dismiss()
                        }
                    }
                    if places.intoAdmin {
                        row(places.adminName + "…", id: "admin") { askingStay = true }
                    }
                    if places.inAdmin {
                        row("Move Out of \(places.adminName)", id: "out-of-admin") {
                            target.host.moveOutOfAdmin(target.session.id)
                            dismiss()
                        }
                    }
                    ForEach(places.elsewhere, id: \.id) { other in
                        row(other.record.name, id: other.id) {
                            migration = SessionMigration(session: target.session, from: target.host, to: other)
                        }
                        .disabled(places.elsewhereWaits)
                    }
                } footer: {
                    Text(places.said)
                }
            }
            .insetGroupedForm()
            .navigationTitle("Migrate “\(target.session.title)”")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("migrate-cancel")
                }
            }
        }
        .presentationDetentsMediumLarge()
    }

    private func row(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).rowLabel() }
            .buttonStyle(.plain)
            .accessibilityIdentifier("migrate-to-\(id)")
    }
}

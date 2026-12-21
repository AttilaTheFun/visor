// The Visor volume: whether it's there, what it is, its space, whether it's
// left out of Time Machine and Spotlight, and what can be done: Create (at a
// size chosen once), Leave Out, and Remove….

import DiskVolumes
import SwiftUI

struct VolumeCard: View {
    @Bindable var model: VolumesModel
    @State private var confirmingRemove = false
    @State private var typed = ""

    /// What the person types to remove it.
    static let removePhrase = "delete Visor"

    private var state: VolumeState? { model.visor }
    private let role = VolumeRole.visor

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    row("Status", status)
                    row("Path", state?.path ?? role.mountPoint)
                    row("Format", format)
                    if let volume = state?.volume {
                        row("Size", volume.quota > 0 ? ByteSize.describe(volume.quota) : "No limit")
                        row("Used", state?.usedDescription ?? "—")
                        row("Free", state?.available.map(ByteSize.describe) ?? "—")
                        row("Time Machine", backups)
                        if let exclusions = model.visorExclusions {
                            row("Spotlight", exclusions.spotlightIndexed == false ? "Not indexed" : "Indexed")
                        }
                    } else if canCreate {
                        sizeRow
                    }
                }
                ForEach(notes, id: \.self) { note in
                    Label(note, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if state?.inPlaceUUID != nil {
                        Button("Remove…", role: .destructive) {
                            typed = ""
                            confirmingRemove = true
                        }
                        .disabled(model.isBusy)
                    }
                    Spacer()
                    if needsExclusion {
                        Button("Leave Out") { Task { await model.excludeVisor() } }
                            .disabled(model.isBusy)
                            .help("Leaves every folder on it out of Time Machine, and turns Spotlight off on it.")
                    }
                    if canCreate {
                        Button("Create") { Task { await model.create() } }
                            .disabled(model.isBusy)
                    }
                }
            }
            .padding(6)
        } label: {
            Text(role.volumeName).font(.headline)
        }
        .alert("Remove the Visor volume?", isPresented: $confirmingRemove) {
            TextField(Self.removePhrase, text: $typed)
            Button("Remove", role: .destructive) { Task { await model.remove() } }
                .disabled(typed != Self.removePhrase)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything on it is deleted: the containers' sessions, their checkouts, Visor's data and logs, and the containers. Type “\(Self.removePhrase)” to remove it.")
        }
    }

    private var canCreate: Bool {
        if case .create = state?.plan { return true }
        return false
    }

    private var needsExclusion: Bool {
        guard state?.isMountedInPlace == true else { return false }
        return model.includedFolders?.isEmpty == false || model.visorExclusions?.spotlightIndexed != false
    }

    private var backups: String {
        guard let included = model.includedFolders else { return "—" }
        return included.isEmpty ? "Left out" : "Backed up: \(included.joined(separator: ", "))"
    }

    private var status: String {
        switch state?.plan {
        case nil: "Looking…"
        case .adopt?: "Exists (\(state?.volume?.device ?? ""))"
        case .create?: "Not created yet"
        case .blocked?: "Can't be used as it is"
        }
    }

    private var format: String {
        guard let state else { return "—" }
        guard state.exists else { return "\(state.format) (when created)" }
        // "Case-sensitive APFS" says so; plain "APFS" is case-insensitive.
        return state.isCaseSensitive == false ? "\(state.format) (case-insensitive)" : state.format
    }

    private var notes: [String] {
        guard let state else { return [] }
        if case let .blocked(why) = state.plan { return [why] + state.notes }
        return state.notes
    }

    private var sizeRow: some View {
        GridRow {
            Text("Size").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    TextField("256", text: $model.size)
                        .frame(width: 80)
                        .multilineTextAlignment(.trailing)
                        .disabled(model.isBusy)
                    Text("GB").foregroundStyle(.secondary)
                }
                Text(sizeHelp).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var sizeHelp: String {
        let most = model.maximumSize.map { "up to \(ByteSize.describe($0)) here" } ?? ""
        return "Set once, when it's made: it can't be changed after. \(most)".trimmingCharacters(in: .whitespaces)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }
}

// The window: the Visor volume, then any older volumes this Mac still has.

import DiskVolumes
import SwiftUI

/// The Visor volume, made or checked; a Mac's older volumes, shown; a
/// refresh, and where Visor reads them from.
struct VolumesView: View {
    @Bindable var model: VolumesModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Visor keeps its containers' files on one volume of this Mac's disk: their sessions, checkouts, data, logs and the containers themselves. Visor without containers needs none.")
                    .foregroundStyle(.secondary)
                VolumeCard(model: model)
                if !model.olderVolumes.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("This Mac was set up with separate volumes, which Visor keeps using here. They move into the Visor volume's folders when Visor moves to a new Mac.")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(model.olderVolumes, id: \.role) { state in
                                OlderVolumeRow(model: model, state: state)
                            }
                        }
                        .padding(6)
                    } label: {
                        Text("Older volumes").font(.headline)
                    }
                }
                Text(model.statusLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(20)
        }
        .toolbar {
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    .disabled(model.isBusy)
            }
            if model.isBusy {
                ToolbarItem { ProgressView().controlSize(.small) }
            }
        }
        .alert("Visor Disk Utility", isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.failure ?? "")
        }
    }
}

/// One older volume: where it is, its space, and its owner's Fix.
private struct OlderVolumeRow: View {
    @Bindable var model: VolumesModel
    let state: VolumeState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(state.role.volumeName).bold()
                Text(state.path).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                Text(state.usedDescription.map { "\($0) used" } ?? "").foregroundStyle(.secondary)
            }
            if let owner = model.foreignOwner(state.role) {
                HStack {
                    Label("Owned by \(owner): Visor can't write here.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Fix") { Task { await model.fixOwner(state.role) } }
                        .disabled(model.isBusy)
                        .help("Gives \(state.role.mountPoint) to you (chown, chmod 775), with the administrator's prompt.")
                }
            }
            ForEach(state.notes, id: \.self) { note in
                Label(note, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// Settings › General: what Visor left in the home folder from before its
// volume (HomeLeftovers), once its data is on the Visor volume: each with
// its size and Show in Finder, and Remove… once asked and confirmed. A
// folder holding sessions' working folders says so first. Never removed by
// itself. Shown only when there is something.

import AppKit
import DiskVolumes
import SwiftUI

struct HomeLeftoversSection: View {
    @State private var found: [HomeLeftover] = []
    @State private var removing: HomeLeftover?
    @State private var problem: String?

    var body: some View {
        Group {
            if !found.isEmpty {
                Section {
                    ForEach(found) { leftover in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(leftover.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                Text(ByteCountFormatter.string(fromByteCount: leftover.bytes, countStyle: .file)
                                     + (leftover.holdsSessions ? ": holds sessions' working folders" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: leftover.path)]) }
                            Button("Remove…", role: .destructive) { removing = leftover }
                        }
                    }
                    if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
                } header: {
                    Text("Left in the Home Folder")
                } footer: {
                    Text("Visor's data is on the Visor volume. These are from before it, and Visor no longer uses them.")
                }
            }
        }
        .task { await look() }
        .confirmationDialog(removing.map { "Remove \($0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))?" } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) {
                if let leftover = removing { Task { await remove(leftover) } }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text(removing?.holdsSessions == true
                 ? "It holds the working folders of sessions moved to this Mac before the Visor volume. Anything only there is deleted with it."
                 : "It's deleted, not moved to the Trash.")
        }
    }

    private func look() async {
        let bundleID = MacPlaces.own, folders = MacPlaces.folders
        found = await Task.detached { folders.homeLeftovers(bundleID: bundleID) }.value
    }

    private func remove(_ leftover: HomeLeftover) async {
        let path = leftover.path
        let failure = await Task.detached { () -> String? in
            do {
                try FileManager.default.removeItem(atPath: path)
                return nil
            } catch {
                return "\(path) couldn't be removed: \(error.localizedDescription)"
            }
        }.value
        problem = failure
        await look()
    }
}

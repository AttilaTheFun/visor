// Settings › General: what Visor left in the home folder from before its
// volume (HomeLeftovers), once its data is on the Visor volume: each with
// its size and Show in Finder, and Move to Trash… once asked and confirmed
// (to the Trash, so it can be put back; never deleted outright). A folder
// holding sessions' working folders says so first. Never moved by itself. Shown only when there is something.

import AppKit
import DiskVolumes
import SwiftUI

struct HomeLeftoversSection: View {
    @State private var found: [HomeLeftover] = []
    @State private var trashing: HomeLeftover?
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
                            Button("Move to Trash…", role: .destructive) { trashing = leftover }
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
        .confirmationDialog(trashing.map { "Move \($0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) to the Trash?" } ?? "",
                            isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let leftover = trashing { Task { await moveToTrash(leftover) } }
                trashing = nil
            }
            Button("Cancel", role: .cancel) { trashing = nil }
        } message: {
            Text(trashing?.holdsSessions == true
                 ? "It holds the working folders of sessions moved to this Mac before the Visor volume. Look in it before you empty the Trash."
                 : "It goes to the Trash, where you can put it back until you empty it.")
        }
    }

    private func look() async {
        let bundleID = MacPlaces.own, folders = MacPlaces.folders
        found = await Task.detached { folders.homeLeftovers(bundleID: bundleID) }.value
    }

    private func moveToTrash(_ leftover: HomeLeftover) async {
        let path = leftover.path
        let failure = await Task.detached { () -> String? in
            do {
                // The Trash, never deleted outright: a folder of sessions
                // may hold work that's only there. Where it can't go to the
                // Trash, it stays, and says why.
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                return nil
            } catch {
                return "\(path) couldn't be moved to the Trash, so it's where it was: \(error.localizedDescription)"
            }
        }.value
        problem = failure
        await look()
    }
}

// One of a container's earlier disks, set aside whole when its image was
// changed, or its size on one that had boxes, or set aside to recover from
// when it was damaged or replaced by a New Disk (KeptDisk), in Settings: its
// image and size, and its Delete…, the only thing that removes one.

import DiskVolumes
import Foundation
import SwiftUI
import VisorContainerCore

@MainActor
struct KeptDiskRow: View {
    var disk: KeptDisk
    /// The container's, admin or Sessions.
    var admin: Bool
    /// After a Delete, done or not.
    var changed: () -> Void
    @State private var asking = false
    @State private var problem: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading) {
                Text(disk.recovery ? "Disk set aside to recover from, of image \(disk.image.short)" : "Earlier disk, of image \(disk.image.short)")
                Text((freed.map { "Takes up to \($0). " } ?? "") + (disk.recovery
                     ? "It was damaged, or replaced by a New Disk, at \(disk.gib) GiB. It doesn't come back by itself: recover what you need from it, then delete it."
                     : "It's back when the container starts on that image, at \(disk.gib) GiB, again."))
                    .font(.caption).foregroundColor(.secondary)
                if let problem { Text(problem).font(.caption).foregroundColor(.red) }
            }
            Spacer()
            Button("Delete…") { asking = true }.accessibilityIdentifier("container-kept-disk-delete")
        }
        .confirmationDialog("Delete the disk of image \(disk.image.short)?", isPresented: $asking) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text((freed.map { "Frees up to \($0). " } ?? "") + "What agents installed on it, its caches, builds' output and shell history are gone for good"
                 + (disk.recovery ? ". " : ", and going back to that image starts on an empty disk. ")
                 + "Sessions, sign-ins and checkouts aren't on it.")
        }
    }

    private var freed: String? { disk.allocatedBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } }

    /// The container's disks set aside now.
    static func disks(admin: Bool) -> [KeptDisk] {
        let volumes = DiskVolumes.locate(dataDirectory: MacPlaces.folders.data)
        return (try? ContainerLayout.locate(volumes, container: admin ? ContainerLayout.admin : ContainerLayout.sessions))?.keptDisks() ?? []
    }

    private func delete() {
        do {
            // As it is now: it may have gone back into use since it was listed.
            if Self.disks(admin: admin).contains(disk) { try disk.delete() }
            problem = nil
        } catch {
            problem = "It couldn't be deleted: \(error.localizedDescription)"
        }
        changed()
    }
}

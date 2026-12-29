// A container's disks of other images, set aside whole when its image was
// changed (KeptDisk), in Settings: each with its size, deleted by a click
// here alone.

import DiskVolumes
import Foundation
import SwiftUI
import VisorContainerCore

@MainActor
struct KeptDisksRow: View {
    var admin: Bool
    /// What it runs from now: another look is taken when that changes.
    var running: String?
    @State private var disks: [KeptDisk] = []
    @State private var deleting: KeptDisk?
    @State private var asking = false
    @State private var problem: String?

    var body: some View {
        Group {
            ForEach(disks) { disk in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading) {
                        Text("Earlier disk, of image \(disk.image.short)")
                        Text(Self.detail(disk)).font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Delete…") {
                        deleting = disk
                        asking = true
                    }
                }
            }
            if let problem { Text(problem).font(.caption).foregroundColor(.red) }
        }
        .task(id: running) { look() }
        .confirmationDialog("Delete this disk?", isPresented: $asking, presenting: deleting) { disk in
            Button("Delete", role: .destructive) { delete(disk) }
            Button("Cancel", role: .cancel) {}
        } message: { disk in
            Text((disk.allocatedBytes.map { "Up to " + Self.size($0) + " is freed. " } ?? "")
                 + "What agents installed on it, its caches, builds' output and shell history are gone for good, and going back to image \(disk.image.short) "
                 + "starts on an empty disk. Sessions, sign-ins and checkouts aren't on it.")
        }
    }

    private static func detail(_ disk: KeptDisk) -> String {
        let size = disk.allocatedBytes.map { "takes up to " + Self.size($0) + " · " } ?? ""
        return size + "back when the container starts on that image, at \(disk.gib) GiB, again"
    }

    private static func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    private var layout: ContainerLayout? {
        try? ContainerLayout.locate(DiskVolumes.locate(dataDirectory: MacPlaces.folders.data),
                                    container: admin ? ContainerLayout.admin : ContainerLayout.sessions)
    }

    private func look() { disks = layout?.keptDisks() ?? [] }

    private func delete(_ disk: KeptDisk) {
        do {
            // As it is now: it may have gone back into use since it was listed.
            if layout?.keptDisks().contains(disk) == true { try disk.delete() }
            problem = nil
        } catch {
            problem = "It couldn't be deleted: \(error.localizedDescription)"
        }
        look()
    }
}

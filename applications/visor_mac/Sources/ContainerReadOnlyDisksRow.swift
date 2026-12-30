// The Sessions container's read-only disks, in Settings (docs/containers.md,
// "Read-only disks"): each disk a person added (its place, its file, and
// whether it's there), with Remove and, when it was left off, Check Again;
// and an Add row (the file's path, its place, its SHA-256). Adding reads the
// whole file to compare the checksum, which takes a while for a large disk.
// Visor never writes, copies or deletes the file.

import Foundation
import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct ContainerReadOnlyDisksRow: View {
    var disks: [ContainerReadOnlyDisk]
    /// How each stands at the last start (by place); empty before one.
    var status: [ContainerReadOnlyDiskStatus]
    var client: VisorAgentServer
    /// After a change, so the controls are read again.
    var reload: () -> Void
    @State private var path = ""
    @State private var place = ""
    @State private var sha = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        Group {
            ForEach(disks, id: \.place) { disk in
                VStack(alignment: .leading) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading) {
                            Text("Read-only disk at \(disk.place)")
                            Text(disk.path).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                            Text(state(of: disk)).font(.caption).foregroundColor(off(disk) == nil ? .secondary : .orange)
                        }
                        Spacer()
                        if off(disk) != nil {
                            Button("Check Again") { act { try await client.checkContainerReadOnlyDisk(place: disk.place) } }.disabled(busy)
                        }
                        Button("Remove", role: .destructive) { act { try await client.removeContainerReadOnlyDisk(place: disk.place) } }.disabled(busy)
                    }
                }
            }
            VStack(alignment: .leading) {
                Text("Add a read-only disk").font(.caption).foregroundColor(.secondary)
                TextField("The disk image file on this Mac, such as /Volumes/…/data.ext4", text: $path)
                TextField("Its place in the container, such as /opt/data", text: $place)
                TextField("Its SHA-256 (64 hexadecimal digits)", text: $sha)
                HStack {
                    Button("Add…") { add() }
                        .disabled(busy || path.trimmingCharacters(in: .whitespaces).isEmpty
                                  || place.trimmingCharacters(in: .whitespaces).isEmpty || sha.trimmingCharacters(in: .whitespaces).isEmpty)
                    if busy { ProgressView().controlSize(.small) }
                }
                Text("Adding reads the whole file to check the SHA-256, which takes a while for a large disk. The disk is attached read-only "
                     + "from the container's next start; nothing in it can write to the file. Visor never changes or deletes the file.")
                    .font(.caption).foregroundColor(.secondary)
                if let problem { Text(problem).font(.caption).foregroundColor(.red) }
            }
        }
    }

    /// The disk's status at the last start, by place.
    private func off(_ disk: ContainerReadOnlyDisk) -> String? {
        status.first { $0.place == disk.place }.flatMap { $0.attached ? nil : ($0.off ?? "left off") }
    }

    private func state(of disk: ContainerReadOnlyDisk) -> String {
        guard let entry = status.first(where: { $0.place == disk.place }) else { return "There from the container's next start." }
        if entry.attached { return "In the container, read-only." }
        return "Left off: \(entry.off ?? "it couldn't be attached"). It's not in the container until this is fixed."
    }

    private func add() {
        let (p, pl, s) = (path.trimmingCharacters(in: .whitespaces), place.trimmingCharacters(in: .whitespaces), sha.trimmingCharacters(in: .whitespaces))
        act(clearOnSuccess: true) { try await client.addContainerReadOnlyDisk(path: p, place: pl, sha256: s) }
    }

    private func act(clearOnSuccess: Bool = false, _ call: @escaping () async throws -> ServerControls) {
        busy = true
        Task {
            do {
                _ = try await call()
                problem = nil
                if clearOnSuccess { path = ""; place = ""; sha = "" }
                reload()
            } catch {
                problem = VisorAgentServer.problem(error)
            }
            busy = false
        }
    }
}

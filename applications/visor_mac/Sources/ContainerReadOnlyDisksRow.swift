// The Sessions container's read-only disks, in Settings (docs/containers.md,
// "Read-only disks"): each disk a person added (its place, its file, and
// whether it's there), with Remove and, when it was left off, Check Again;
// an Add row (the file's path, its place, its SHA-256); and, while a file is
// being read for its checksum (adding one, or Check Again), how far it's got
// and a Cancel. Reading the whole file takes a while for a large disk, so it
// goes on in the background, one at a time. Visor never writes, copies or
// deletes the file.

import Foundation
import SwiftUI
import VisorClient
import VisorProtocol

@MainActor
struct ContainerReadOnlyDisksRow: View {
    var disks: [ContainerReadOnlyDisk]
    /// How each stands at the last start (by place); empty before one.
    var status: [ContainerReadOnlyDiskStatus]
    /// The file being read now (adding one, or Check Again); nil when none is.
    var work: ContainerReadOnlyDiskWork?
    var client: VisorAgentServer
    /// After a change, so the controls are read again.
    var reload: () -> Void
    @State private var path = ""
    @State private var place = ""
    @State private var sha = ""
    @State private var busy = false
    @State private var problem: String?
    /// The place of a disk being added: its Add fields are kept (so a late
    /// checksum failure doesn't lose the typing) until it joins the list.
    @State private var adding: String?

    /// Whether a file is being read now (so a second add or check waits).
    private var reading: Bool { work?.phase == .reading }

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
                            Button("Check Again") { act { try await client.checkContainerReadOnlyDisk(place: disk.place) } }.disabled(busy || reading)
                        }
                        Button("Remove", role: .destructive) { act { try await client.removeContainerReadOnlyDisk(place: disk.place) } }.disabled(busy || reading)
                    }
                }
            }
            if let work { workRow(work) }
            VStack(alignment: .leading) {
                Text("Add a read-only disk").font(.caption).foregroundColor(.secondary)
                TextField("Disk image file on this Mac", text: $path, prompt: Text(verbatim: "/Volumes/…/data.ext4"))
                TextField("Its place in the container", text: $place, prompt: Text(verbatim: "/opt/data"))
                TextField("Its SHA-256", text: $sha, prompt: Text("64 hexadecimal digits"))
                HStack {
                    Button("Add…") { add() }
                        .disabled(busy || reading || path.trimmingCharacters(in: .whitespaces).isEmpty
                                  || place.trimmingCharacters(in: .whitespaces).isEmpty || sha.trimmingCharacters(in: .whitespaces).isEmpty)
                    if busy { ProgressView().controlSize(.small) }
                }
                Text("Adding reads the whole file to check the SHA-256, which takes a while for a large disk; it goes on in the background, "
                     + "one at a time. The disk is attached read-only from the container's next start, and must be outside the shared folders "
                     + "so nothing in the container can change it. Visor never changes or deletes the file.")
                    .font(.caption).foregroundColor(.secondary)
                if let problem { Text(problem).font(.caption).foregroundColor(.red) }
            }
        }
        .onChange(of: disks.map(\.place)) { clearAddFieldsWhenAdded() }
    }

    /// The file being read now, with how far it's got, or why it couldn't be
    /// added or matched, and Cancel.
    @ViewBuilder private func workRow(_ work: ContainerReadOnlyDiskWork) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading) {
                Text((work.kind == .add ? "Adding a read-only disk at " : "Checking the read-only disk at ") + work.place)
                Text(work.path).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                if work.phase == .failed {
                    Text(work.message ?? "The file couldn't be read.").font(.caption).foregroundColor(.red).textSelection(.enabled)
                } else {
                    Text(readingDetail(work)).font(.caption).foregroundColor(.secondary)
                }
            }
            Spacer()
            if work.phase == .reading { ProgressView().controlSize(.small) }
            Button(work.phase == .failed ? "Dismiss" : "Cancel") { act { try await client.cancelContainerReadOnlyDisk() } }.disabled(busy)
        }
    }

    private func readingDetail(_ work: ContainerReadOnlyDiskWork) -> String {
        let done = ByteCountFormatter.string(fromByteCount: Int64(min(work.bytesRead, UInt64(Int64.max))), countStyle: .file)
        guard work.totalBytes > 0 else { return "Reading the file for its SHA-256: \(done) so far." }
        let total = ByteCountFormatter.string(fromByteCount: Int64(min(work.totalBytes, UInt64(Int64.max))), countStyle: .file)
        // Clamp before converting: a bad server could send bytesRead over
        // totalBytes, and Int() of a value past Int.max would trap.
        let fraction = min(1, max(0, Double(work.bytesRead) / Double(work.totalBytes)))
        return "Reading the file for its SHA-256: \(done) of \(total) (\(Int((fraction * 100).rounded()))%)."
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
        adding = pl   // keep the fields until this disk joins the list
        act { try await client.addContainerReadOnlyDisk(path: p, place: pl, sha256: s) }
    }

    private func act(_ call: @escaping () async throws -> ServerControls) {
        busy = true
        Task {
            do {
                _ = try await call()
                problem = nil
                reload()
            } catch {
                problem = VisorAgentServer.problem(error)
            }
            busy = false
        }
    }

    /// Once the disk being added has joined the list (its read matched), empty
    /// the Add fields; a failed read keeps them, so nothing has to be retyped.
    private func clearAddFieldsWhenAdded() {
        guard let adding, disks.contains(where: { $0.place == adding }) else { return }
        path = ""; place = ""; sha = ""
        self.adding = nil
    }
}

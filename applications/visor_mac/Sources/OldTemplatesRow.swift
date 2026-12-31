// The unpacked copies of images that neither container starts from any more
// (OldTemplate), in Settings: the room they take, and Clear…. A day after
// an update Visor removes them itself, all but the last (OldTemplateSweep). Nothing is shown while there are none.

import DiskVolumes
import Foundation
import SwiftUI
import VisorContainer
import VisorContainerCore
import VisorProtocol
import VisorServer

@MainActor
struct OldTemplatesRow: View {
    var settings: ServerControls.Settings
    @State private var old: [OldTemplate] = []
    @State private var asking = false
    @State private var problem: String?

    var body: some View {
        Group {
            if !old.isEmpty || problem != nil {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading) {
                        Text("Copies of earlier images")
                        Text("\(old.count == 1 ? "One takes" : "\(old.count) take") up to \(room). No container starts from \(old.count == 1 ? "it" : "them") any more. "
                             + "Visor removes such copies a day after an update, but for the one before, which makes going back quick.")
                            .font(.caption).foregroundColor(.secondary)
                        if let problem { Text(problem).font(.caption).foregroundColor(.red) }
                    }
                    Spacer()
                    Button("Clear…") { asking = true }.accessibilityIdentifier("container-old-images-clear")
                }
            }
        }
        .task(id: "\(settings.containerImage.address) \(settings.containerImageDigest) \(settings.containerDiskGiB ?? 0) "
              + "\(settings.adminContainerImage.address) \(settings.adminContainerImageDigest) \(settings.adminContainerDiskGiB ?? 0)") { old = Self.look(settings) }
        .confirmationDialog("Clear copies of earlier images?", isPresented: $asking) {
            Button("Clear", role: .destructive) { clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Frees up to \(room). The containers' own disks stay, and so do the disks set aside with the copies they need. "
                 + "Choosing one of these images again unpacks it again, which takes a few minutes.")
        }
    }

    private var room: String { ByteCountFormatter.string(fromByteCount: Int64(old.reduce(0) { $0 + $1.allocatedBytes }), countStyle: .file) }

    private static var layout: ContainerLayout? { try? ContainerLayout.locate(DiskVolumes.locate(dataDirectory: MacPlaces.folders.data)) }

    /// None while either container's image can't be told: it might be its.
    static func look(_ settings: ServerControls.Settings) -> [OldTemplate] {
        let sessions = ContainerSettingsSection.look(settings.containerImage, digest: settings.containerImageDigest, diskGiB: settings.containerDiskGiB).image
        let admin = ContainerSettingsSection.look(settings.adminContainerImage, digest: settings.adminContainerImageDigest,
                                                  diskGiB: settings.adminContainerDiskGiB).image
        guard let layout, let sessions, let admin else { return [] }
        return layout.oldTemplates(besides: [(sessions, settings.containerDiskGiB ?? ContainerSettings.defaultDiskGiB),
                                             (admin, settings.adminContainerDiskGiB ?? ContainerSettings.defaultDiskGiB)])
    }

    private func clear() {
        Task {
            // As it is now: an image may have been chosen again since.
            let now = Self.look(settings)
            do {
                if let layout = Self.layout { try await OldTemplate.delete(old.filter(now.contains), in: layout) }
                problem = nil
            } catch {
                problem = "Not all were cleared: \(error.localizedDescription)"
            }
            old = Self.look(settings)
        }
    }
}

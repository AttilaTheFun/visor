// The window's state: the survey, the size typed, and what's running.

import AppKit
import DiskVolumes
import Foundation
import Observation

/// What the window shows and does. diskutil runs off the main actor
/// (DiskTool); each look at the disks writes volumes.json for Visor.
@MainActor @Observable
final class VolumesModel {
    private(set) var states: [VolumeRole: VolumeState] = [:]
    /// The size typed for a new Visor volume, in gigabytes.
    var size = ""
    private(set) var isBusy = false
    /// The last failure, for an alert.
    var failure: String?
    /// Where volumes.json was last written, or why it wasn't.
    private(set) var statusLine = ""
    /// Each role's mount point's owner, as last looked (Visor's own, in place).
    private(set) var owners: [VolumeRole: String] = [:]
    /// Whether the Visor volume is indexed by Spotlight, as last looked; nil
    /// without it.
    private(set) var visorExclusions: VolumeExclusions?
    /// The Visor volume's top-level folders Time Machine would back up, as
    /// last looked; nil without it.
    private(set) var includedFolders: [String]?

    /// The Visor volume's state, as last looked.
    var visor: VolumeState? { states[.visor] }

    /// The volumes of a Mac set up before one volume (Sessions, Sources,
    /// Admin) that are there: shown, not made.
    var olderVolumes: [VolumeState] {
        [VolumeRole.sessions, .sources, .admin].compactMap { states[$0] }.filter(\.exists)
    }

    /// The most a new Visor volume may be, in the boot container now; nil
    /// before a look, or once it exists.
    var maximumSize: Int64? {
        guard let visor, case .create = visor.plan, let container = visor.container else { return nil }
        return VisorVolumeSize.maximum(in: container)
    }

    func refresh() async {
        await perform { try DiskTool.survey() }
    }

    /// The Visor volume made at the size typed, as the person (no prompt):
    /// Spotlight off, then its folders made and left out of Time Machine.
    func create() async {
        guard let visor else { return }
        guard let bytes = ByteSize.gigabytes(size), bytes > 0 else {
            failure = "The Visor volume's size is a number of gigabytes."
            return
        }
        await perform {
            let survey = try DiskTool.change(visor.createVisorCommands(size: bytes), route: .asUser)
            let problems = DiskTool.prepareFolders()
            if !problems.isEmpty { throw DiskVolumesError.failed(problems.joined(separator: "\n")) }
            return survey
        }
    }

    /// The Visor volume deleted, with everything on it, once the person has
    /// confirmed it (the window's dialog); refused while Visor runs.
    func remove() async {
        guard let visor else { return }
        guard !DiskTool.visorIsRunning else {
            failure = "Quit Visor first: its server keeps its data and sessions on this volume."
            return
        }
        await perform { try DiskTool.change(visor.removeCommands(), route: .asUser, removingVisor: true) }
    }

    /// An older volume's mount point given to the person (Fix: chown
    /// <user>:staff, chmod 775, the administrator prompt).
    func fixOwner(_ role: VolumeRole) async {
        guard let state = states[role] else { return }
        await perform {
            try DiskTool.change(state.ownershipCommands(user: DiskTool.user), route: .administratorPrompt, fixing: [role])
        }
    }

    /// Who owns a volume's mount point, when it isn't the person running
    /// Visor Disk Utility (Visor can't write there); nil when it is, or the
    /// volume isn't Visor's own in place.
    func foreignOwner(_ role: VolumeRole) -> String? {
        guard let owner = owners[role], owner != DiskTool.user else { return nil }
        return owner
    }

    /// The Visor volume left out again where it isn't: Spotlight turned off
    /// when it's found indexing, and every top-level folder left out of Time
    /// Machine (made, where one of Visor's is missing).
    func excludeVisor() async {
        guard let visor, let exclusions = visorExclusions else { return }
        await perform {
            let commands = try visor.exclusionCommands(exclusions)
            let survey = commands.isEmpty ? try DiskTool.survey() : try DiskTool.change(commands, route: .asUser)
            let problems = DiskTool.prepareFolders()
            if !problems.isEmpty { throw DiskVolumesError.failed(problems.joined(separator: "\n")) }
            return survey
        }
    }

    /// Runs a look or a change off the main actor, then shows the disks as
    /// they are and writes volumes.json, and looks at the owners and the
    /// Visor volume's exclusions.
    private func perform(_ work: @escaping @Sendable () throws -> DiskSurvey) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let survey = try await Task.detached(operation: work).value
            await apply(survey)
        } catch DiskVolumesError.cancelled {
            // The person said no at the prompt: nothing to report.
        } catch {
            failure = "\(error)"
            if let survey = try? await Task.detached(operation: { try DiskTool.survey() }).value {
                await apply(survey)
            }
        }
    }

    private func apply(_ survey: DiskSurvey) async {
        for role in VolumeRole.allCases {
            states[role] = survey.state(for: role)
        }
        owners = Dictionary(uniqueKeysWithValues: VolumeRole.allCases.compactMap { role in
            survey.state(for: role).inPlaceUUID == nil ? nil : DiskTool.owner(of: role.mountPoint).map { (role, $0) }
        })
        let inPlace = survey.state(for: .visor).isMountedInPlace
        visorExclusions = inPlace ? await Task.detached { DiskTool.exclusions() }.value : nil
        includedFolders = inPlace ? await Task.detached { DiskTool.includedFolders() }.value : nil
        // A new volume's size: the default, or what there's room for.
        if size.isEmpty, let visor, case .create = visor.plan, let container = visor.container {
            size = Self.gigabytes(VisorVolumeSize.suggested(in: container))
        }
        do {
            statusLine = "Visor reads these from \(try DiskTool.writeStatus(survey).path)."
        } catch {
            statusLine = "volumes.json couldn't be written: \(error.localizedDescription)"
        }
    }

    /// Bytes as the gigabytes a field shows ("" for none).
    static func gigabytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        let tenths = (bytes * 10 + ByteSize.gigabyte / 2) / ByteSize.gigabyte
        return tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)"
    }
}

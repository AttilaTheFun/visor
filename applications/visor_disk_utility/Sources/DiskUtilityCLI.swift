// The app's command line: the same survey, plan, guard and commands as its
// window, for a script or a test machine.

import DiskVolumes
import Foundation

/// `Visor Disk Utility status`; `… create visor [--size-gb <n>]` (256
/// unless given: fixed, set once), as the person, its folders made and left
/// out of Time Machine; `… remove visor --yes`, everything on it deleted
/// (refused while Visor runs); `… exclude-visor`: Spotlight turned off on
/// it where it's found indexing, and every top-level folder left out of
/// Time Machine; `… fix-owner sessions|sources|visor|admin`: an older
/// volume's mount point given to the person running it (chown
/// <user>:staff, chmod 775; `--sudo` for `sudo -n` instead of the
/// administrator prompt). Each writes volumes.json after.
enum DiskUtilityCLI {
    static let verbs: Set<String> = ["status", "create", "remove", "fix-owner", "exclude-visor"]

    /// Runs and exits when the arguments are a command; else returns, for
    /// the app.
    static func handle(_ arguments: [String]) {
        guard arguments.count > 1, verbs.contains(arguments[1]) else { return }
        do {
            try run(Array(arguments.dropFirst()))
            exit(0)
        } catch {
            // What was printed first, then the error, in that order in a pipe.
            fflush(stdout)
            FileHandle.standardError.write(Data("visor-disk-utility: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func run(_ arguments: [String]) throws {
        let route: PrivilegeRoute = arguments.contains("--sudo") ? .sudo : .administratorPrompt
        var survey = try DiskTool.survey()
        switch arguments[0] {
        case "create":
            guard arguments.count > 1, arguments[1] == VolumeRole.visor.rawValue else {
                throw DiskVolumesError.blocked("create visor [--size-gb <n>]: Sessions, Sources and Admin are its folders now")
            }
            let commands = try survey.state(for: .visor).createVisorCommands(size: try size(arguments, "--size-gb") ?? VisorVolumeSize.defaultBytes)
            commands.forEach { print("running: \($0)") }
            survey = try DiskTool.change(commands, route: .asUser)
            try folders()
        case "remove":
            guard arguments.count > 1, arguments[1] == VolumeRole.visor.rawValue, arguments.contains("--yes") else {
                throw DiskVolumesError.blocked("remove visor --yes: deletes the Visor volume and everything on it")
            }
            guard !DiskTool.visorIsRunning else { throw DiskVolumesError.blocked("Quit Visor first: its server keeps its data on this volume.") }
            let commands = try survey.state(for: .visor).removeCommands()
            commands.forEach { print("running: \($0)") }
            survey = try DiskTool.change(commands, route: .asUser, removingVisor: true)
        case "fix-owner":
            guard arguments.count > 1, let role = VolumeRole(rawValue: arguments[1]) else {
                throw DiskVolumesError.blocked("fix-owner sessions|sources|visor")
            }
            let commands = try survey.state(for: role).ownershipCommands(user: DiskTool.user)
            commands.forEach { print("running: \($0)") }
            survey = try DiskTool.change(commands, route: route, fixing: [role])
        case "exclude-visor":
            let commands = try survey.state(for: .visor).exclusionCommands(DiskTool.exclusions())
            commands.forEach { print("running: \($0)") }
            if !commands.isEmpty { survey = try DiskTool.change(commands, route: .asUser) }
            try folders()
        default:
            break
        }
        try report(survey)
    }

    /// The volumes as they are, what's to be put right, and volumes.json
    /// written.
    private static func report(_ survey: DiskSurvey) throws {
        for role in VolumeRole.allCases {
            print(describe(survey.state(for: role)))
            if survey.state(for: role).inPlaceUUID != nil, let owner = DiskTool.owner(of: role.mountPoint), owner != DiskTool.user {
                print("  note: owned by \(owner): Visor can't write here (fix-owner \(role.rawValue))")
            }
        }
        if survey.state(for: .visor).isMountedInPlace {
            let included = DiskTool.includedFolders()
            print("Visor: Time Machine: " + (included.isEmpty ? "every folder left out" : "backs up \(included.joined(separator: ", ")) (exclude-visor)"))
            print("Visor: Spotlight: " + (DiskTool.exclusions().spotlightIndexed == false ? "not indexed" : "indexed (exclude-visor)"))
        }
        print("wrote \(try DiskTool.writeStatus(survey).path)")
    }

    /// The Visor volume's folders made and left out of Time Machine; throws
    /// with what couldn't be done.
    private static func folders() throws {
        let problems = DiskTool.prepareFolders()
        guard problems.isEmpty else { throw DiskVolumesError.failed(problems.joined(separator: "\n")) }
        print("folders: made and left out of Time Machine")
    }

    /// `--name <gigabytes>` in bytes; nil when it isn't given.
    private static func size(_ arguments: [String], _ name: String) throws -> Int64? {
        guard let index = arguments.firstIndex(of: name) else { return nil }
        guard index + 1 < arguments.count, let bytes = ByteSize.gigabytes(arguments[index + 1]) else {
            throw DiskVolumesError.blocked("\(name) takes a size in gigabytes.")
        }
        return bytes
    }

    private static func describe(_ state: VolumeState) -> String {
        let plan = switch state.plan {
        case .adopt: "adopt \(state.volume?.device ?? "")"
        case let .create(container): state.role == .visor ? "create in \(container)" : "none (a folder of the Visor volume)"
        case let .blocked(why): "blocked: \(why)"
        }
        var lines = ["\(state.role.volumeName): \(plan)",
                     "  path \(state.path), format \(state.format)"
                         + (state.isCaseSensitive == false ? " (case-insensitive)" : "")]
        if let volume = state.volume {
            lines.append("  used \(state.usedDescription ?? ""), available \(state.available.map(ByteSize.describe) ?? "?"), "
                + "reserve \(volume.reserve > 0 ? ByteSize.describe(volume.reserve) : "none"), "
                + "quota \(volume.quota > 0 ? ByteSize.describe(volume.quota) : "none")")
        }
        lines += state.notes.map { "  note: \($0)" }
        return lines.joined(separator: "\n")
    }
}

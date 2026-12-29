// //tools/e2e/container's command line.

import Foundation
import DiskVolumes
import VisorContainerCore

struct ContainerCheckOptions {
    static let usage = """
        usage: container --linux <folder> [--image <ghcr.io/attilathefun/visor-agent@sha256:…>] [--sessions <folder>]
                         [--cpus <n>] [--memory <GiB>] [--cache <folder>] [--keep] [--admin [--admin-area <folder>]]
                         [--devices </private/tmp/…, a new folder> [--rehearse]]
                         [--github <owner/repository> --owner-token-stdin]

          --linux     Visor's Linux programs (visor-server, relay-client and visor-agent-host links, agent-wrapper),
                      as Visor.app/Contents/Resources/Linux has them, of a build with `relay-client run --forward`
                      and agent-wrapper (container-driver-link's, or later).
          --image     The agent image, by digest (default: /Applications/Visor.app's container.json).
          --sessions  The Sessions volume, shared at the same path (where volumes.json says, else
                      /Volumes/Sessions); a scratch folder is made in it and deleted.
          --cpus      2.  --memory  4 (GiB).
          --cache     A folder kept between runs for the container's layout's assets (the kernel, the image
                      store, the unpacked template), so a rerun skips the fetch and the ~4-minute unpack. Each run's
                      root filesystem clone, logs and staged programs in it are deleted before and after the run.
                      Without it, everything is in the run's /tmp folder and deleted. One run at a time per cache.
          --keep      Keep the scratch data folder (its logs, the root filesystem) instead of deleting it.
          --devices   The devices the container gets, alone (DeviceCheck): everything is in the folder
                      given, made and deleted by the run, and nothing else is shared; it may run beside a Visor in use.
          --rehearse  With --devices: everything but the container itself, also on a Mac that can't run one.
          --admin     The admin container's isolation instead (AdminCheck): a control in a Sessions container, then
                      the admin guest's managed Claude settings, hooks, git and shares. Its output goes in the approve
                      route's PR.
          --admin-area  Where the admin guest's area is made (default: the run's folder in /tmp); never under
                      Sessions or Sources.
          --github    GitHub as the owner instead (GitHubCheck), against a scratch repository of the owner's: from the
                      admin guest a fresh branch pushed, a pull request opened and commented on, as the owner, each a
                      write in the trail; from a Sessions guest (no bot token) the same refused, never as the owner.
                      The pull request is closed at the end; the branch is left (no ref deletes).
          --owner-token-stdin  The owner's GitHub token, one line on standard input (piped, never a terminal): held
                      in memory alone, never in an argument, the environment or a file.
        """

    var linux: URL
    var image: ImageDigest
    var sessions = DiskVolumes.locate(dataDirectory: VisorFolders.locate().data).sessions.path
    var cpus = 2
    var memoryGiB = 4
    var cache: URL?
    var keep = false
    var admin = false
    var adminArea: URL?
    /// `--devices`: the run's own folder.
    var devices: URL?
    /// `--rehearse`: all of a `--devices` run but the container.
    var rehearse = false
    /// `--github`: the scratch repository, `owner/name`.
    var github: String?
    var ownerTokenFromStdin = false

    /// The options, or a problem (and the usage) on standard error and exit 2.
    static func parse(_ arguments: [String]) -> ContainerCheckOptions {
        var linux: URL?
        var image: ImageDigest?
        var options = ContainerCheckOptions(linux: URL(fileURLWithPath: "/"), image: ImageDigest("sha256:" + String(repeating: "0", count: 64))!)
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            if argument == "--keep" {
                options.keep = true
                continue
            }
            if argument == "--rehearse" {
                options.rehearse = true
                continue
            }
            if argument == "--admin" {
                options.admin = true
                continue
            }
            if argument == "--owner-token-stdin" {
                options.ownerTokenFromStdin = true
                continue
            }
            guard let value = rest.popFirst() else { fail("\(argument) takes a value") }
            switch argument {
            case "--linux": linux = URL(fileURLWithPath: value, isDirectory: true)
            case "--image":
                guard let digest = ImageDigest(value) else { fail("\(value) isn't the agent image by digest") }
                image = digest
            case "--sessions": options.sessions = value
            case "--github":
                let parts = value.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) } }) else {
                    fail("--github takes owner/repository")
                }
                options.github = value
            case "--admin-area":
                guard value.hasPrefix("/"), !value.hasPrefix("/Volumes/Sessions"), !value.hasPrefix("/Volumes/Sources") else {
                    fail("--admin-area takes an absolute folder outside Sessions and Sources")
                }
                options.adminArea = URL(fileURLWithPath: value, isDirectory: true)
            case "--devices":
                switch ContainerCheck.deviceFolder(value) {
                case .success(let folder): options.devices = folder
                case .failure(let problem): fail("\(problem)")
                }
            case "--cache":
                guard value.hasPrefix("/") else { fail("--cache takes an absolute folder") }
                options.cache = URL(fileURLWithPath: value, isDirectory: true)
            case "--cpus":
                guard let n = Int(value), n > 0 else { fail("--cpus takes a count") }
                options.cpus = n
            case "--memory":
                guard let n = Int(value), n > 0 else { fail("--memory takes GiB") }
                options.memoryGiB = n
            default: fail("unknown argument \(argument)")
            }
        }
        guard let linux else { fail("--linux is needed") }
        if options.github != nil, !options.ownerTokenFromStdin { fail("--github needs --owner-token-stdin") }
        if options.github != nil, options.admin { fail("--github and --admin are runs of their own") }
        if options.devices != nil, options.admin || options.github != nil || options.cache != nil || options.keep {
            fail("--devices is a run of its own, with its own folder")
        }
        if options.rehearse, options.devices == nil { fail("--rehearse goes with --devices") }
        options.linux = linux
        let installed = ContainerManifest.inResources(URL(fileURLWithPath: "/Applications/Visor.app/Contents/Resources", isDirectory: true))
        guard let chosen = image ?? installed?.image else { fail("--image is needed (no /Applications/Visor.app container.json to take it from)") }
        options.image = chosen
        return options
    }

    static func fail(_ problem: String) -> Never {
        FileHandle.standardError.write(Data("container: \(problem)\n\(usage)\n".utf8))
        exit(2)
    }
}

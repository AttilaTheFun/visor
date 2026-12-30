// //tools/read_only_disk_trial's command line.

import Foundation
import DiskVolumes
import VisorContainerCore

struct Options {
    static let usage = """
        usage: read-only-disk-trial --work <folder> --linux <folder> [--image <ghcr.io/attilathefun/visor-agent@sha256:…>]
                          [--sessions <folder>] [--cpus <n>] [--memory <GiB>] [--size-mib <n>]
                          [--journaled <file>] [--dirty <file>] [--keep]
                          [--quit [--unwritten-mib <n>]]
                          [--box [--disturb <folder>] [--disturb-seconds <n>]]

          --work      A throwaway folder for the trial: the container's layout (the kernel, the image store, the
                      unpacked template, each run's root-filesystem clone and logs) and the ext4 images the trial
                      makes. Prepared from the pins on the first run and checked against them every run, so a copy
                      made with `cp -c` is checked too. MUST be outside Visor's own containers folder and every
                      shared folder (Sessions, the checkouts' folder): the trial refuses to start otherwise and
                      prints the full path it will use first.
          --linux     Visor's Linux programs (visor-server, relay-client and visor-agent-host links, agent-wrapper),
                      as Visor.app/Contents/Resources/Linux has them.
          --image     The agent image, by digest (default: /Applications/Visor.app's container.json).
          --sessions  The Sessions volume, shared at the same path (default: where volumes.json says, else
                      /Volumes/Sessions); a scratch folder is made in it and deleted.
          --cpus      2.  --memory  4 (GiB).
          --size-mib  The size of each ext4 image the trial makes (default 200).
          --journaled A real-mke2fs ext4 image with a journal, made on Linux and brought in the handoff folder
                      (for the attach-and-read checks against a journalled filesystem). It must hold, at its root,
                      a SHA256SUMS over a few files (one of them large) made on Linux: the trial runs
                      `sha256sum -c SHA256SUMS` in the guest, so every file is proven read back byte-for-byte. Its
                      hash is reported.
          --dirty     An ext4 image that wasn't unmounted cleanly (needs-recovery set), made on Linux — the flag
                      may be set by hand (debugfs) rather than left by a real cut-off, which is enough here since
                      the check reads only the flag: the trial shows it is refused at adding, with its reason, and
                      never read or booted.
          --quit      Try the end of Visor instead of the read-only disks (QuitTrial): a quit, a slow one, one
                      during a Stop, TERM during one and TERM alone, each with the disk's header before and after.
          --unwritten-mib  How much the slow ones write to the container's disk just before (default 1500).
          --box       Try boxes instead (BoxTrial), with the helper of --linux's folder.
          --disturb   A folder with what disturbs a box being made (BoxTrial says which files); without one that
                      part isn't run.
          --disturb-seconds  How long each of its cases goes on (default 60).
          --keep      Keep the --work folder (its logs, the clones) instead of deleting the run's own parts.
        """

    var work: URL
    var linux: URL
    var image: ImageDigest
    var sessions = DiskVolumes.locate(dataDirectory: VisorFolders.locate().data).sessions.path
    var cpus = 2
    var memoryGiB = 4
    var sizeMiB = 200
    var journaled: URL?
    var dirty: URL?
    var keep = false
    var quit = false
    var unwrittenMiB = 1500
    var box = false
    var disturb: URL?
    var disturbSeconds = 60

    static func parse(_ arguments: [String]) -> Options {
        var work: URL?
        var linux: URL?
        var image: ImageDigest?
        var options = Options(work: URL(fileURLWithPath: "/"), linux: URL(fileURLWithPath: "/"),
                              image: ImageDigest("sha256:" + String(repeating: "0", count: 64))!)
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            if argument == "--keep" { options.keep = true; continue }
            if argument == "--quit" { options.quit = true; continue }
            if argument == "--box" { options.box = true; continue }
            guard let value = rest.popFirst() else { fail("\(argument) takes a value") }
            switch argument {
            case "--work":
                guard value.hasPrefix("/") else { fail("--work takes an absolute folder") }
                work = URL(fileURLWithPath: value, isDirectory: true)
            case "--linux": linux = URL(fileURLWithPath: value, isDirectory: true)
            case "--image":
                guard let digest = ImageDigest(value) else { fail("\(value) isn't the agent image by digest") }
                image = digest
            case "--sessions": options.sessions = value
            case "--cpus":
                guard let n = Int(value), n > 0 else { fail("--cpus takes a count") }
                options.cpus = n
            case "--memory":
                guard let n = Int(value), n > 0 else { fail("--memory takes GiB") }
                options.memoryGiB = n
            case "--size-mib":
                guard let n = Int(value), n > 0 else { fail("--size-mib takes a count") }
                options.sizeMiB = n
            case "--unwritten-mib":
                guard let n = Int(value), n > 0 else { fail("--unwritten-mib takes a count") }
                options.unwrittenMiB = n
            case "--disturb": options.disturb = URL(fileURLWithPath: value, isDirectory: true)
            case "--disturb-seconds":
                guard let n = Int(value), n > 0 else { fail("--disturb-seconds takes a count") }
                options.disturbSeconds = n
            case "--journaled": options.journaled = URL(fileURLWithPath: value)
            case "--dirty": options.dirty = URL(fileURLWithPath: value)
            default: fail("unknown argument \(argument)")
            }
        }
        guard let work else { fail("--work is needed") }
        guard let linux else { fail("--linux is needed") }
        if options.quit, options.box { fail("--quit and --box are two runs") }
        options.work = work
        options.linux = linux
        let installed = ContainerManifest.inResources(URL(fileURLWithPath: "/Applications/Visor.app/Contents/Resources", isDirectory: true))
        guard let chosen = image ?? installed?.image else { fail("--image is needed (no /Applications/Visor.app container.json to take it from)") }
        options.image = chosen
        return options
    }

    static func fail(_ problem: String) -> Never {
        FileHandle.standardError.write(Data("read-only-disk-trial: \(problem)\n\(usage)\n".utf8))
        exit(2)
    }
}

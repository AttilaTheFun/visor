// The devices a container gets: only those it needs (docs/containers.md,
// "Its devices"). The others of its VM are covered as it starts
// (Containerization's masked paths: a file is /dev/null then, a folder
// empty), and its processes make no device files.

public enum ContainerDevices {
    /// What a container's /dev always has, by the kernel's numbers: null,
    /// zero, full, random, urandom, tty, ptmx, and kmsg, the kernel's log,
    /// where agent-wrapper reads which process was ended for memory.
    static let usual: Set<String> = ["1:3", "1:5", "1:7", "1:8", "1:9", "5:0", "5:2", "1:11"]

    /// What is covered. One that a VM doesn't have is passed over.
    public static let covered: [String] = {
        let one = ["autofs", "console", "cpu_dma_latency", "fuse", "hwrng", "infiniband", "loop-control", "net", "rtc0", "vfio", "vsock",
                   "vcs", "vcsa", "vcsu"]
        let disks = "abcdefgh".map { "vd\($0)" }
        let numbered = [("loop", 0..<8), ("ram", 0..<16), ("hvc", 0..<8), ("ttyS", 0..<4), ("tty", 0..<64),
                        ("vport0p", 0..<4), ("vport1p", 0..<4), ("vport2p", 0..<4), ("vport3p", 0..<4), ("vcs", 1..<8), ("vcsa", 1..<8), ("vcsu", 1..<8)]
            .flatMap { name, numbers in numbers.map { "\(name)\($0)" } }
        return (one + disks + numbered).map { "/dev/\($0)" }
    }()

    /// Lists the device files left: /dev's, then those on the container's
    /// own disk, no other (the shared folders aren't walked), at the lowest
    /// priority. Each as its mode and numbers in hex and its path; one that is
    /// covered has /dev/null's.
    public static func listing(disk: String = "/", seconds: Int) -> String {
        let devices = #"-xdev \( -type b -o -type c \) -exec stat -c '%f %t:%T %n'"#
        return "find /dev \(devices) {} +; echo dev-done; "
            + "timeout -s KILL \(seconds) nice -n 19 find '\(disk)' \(devices) {} \\;; [ $? -lt 124 ] && echo disk-done"
    }

    /// What `listing` found that isn't one of the usual, and whether it got
    /// to the end of /dev (which has a null, or the listing itself failed)
    /// and of the disk.
    public static func unexpected(in listing: String) -> (paths: [String], sawDev: Bool, sawDisk: Bool) {
        var paths: [String] = [], sawNull = false, sawDev = false, sawDisk = false
        for line in listing.split(separator: "\n") {
            if line == "dev-done" { sawDev = sawNull }
            if line == "disk-done" { sawDisk = true }
            let parts = line.split(separator: " ", maxSplits: 2)
            guard parts.count == 3, let mode = UInt32(parts[0], radix: 16) else { continue }
            let numbers = parts[1].split(separator: ":").compactMap { UInt32($0, radix: 16) }
            let kind = mode & 0o170000
            guard numbers.count == 2, kind == 0o060000 || kind == 0o020000 else { continue }
            if kind == 0o020000, usual.contains("\(numbers[0]):\(numbers[1])") {
                if numbers == [1, 3] { sawNull = true }
                continue
            }
            // An agent may have named it: nothing but plain letters into the log.
            paths.append(String(parts[2].unicodeScalars.prefix(200).map { (0x20..<0x7f).contains($0.value) ? Character($0) : "?" }))
        }
        return (paths, sawDev, sawDisk)
    }
}

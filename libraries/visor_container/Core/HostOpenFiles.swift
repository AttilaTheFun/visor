// How many files this Mac has open, and how many it may (docs/containers.md,
// "The files it keeps open"): macOS keeps a file open for each shared file
// or folder a container's guest has cached, read or merely listed, until
// the guest forgets it. The guest forgets when its memory runs short, which
// is long after the Mac has run out of files.

public struct HostOpenFiles: Equatable, Sendable {
    /// Open now, in all of the Mac's processes (kern.num_files).
    public var open: Int
    /// The most the Mac may have open (kern.maxfiles).
    public var most: Int
    /// The most one process may (kern.maxfilesperproc): a container's VM
    /// is one process.
    public var mostPerProcess: Int

    public init(open: Int, most: Int, mostPerProcess: Int) {
        self.open = open
        self.most = most
        self.mostPerProcess = mostPerProcess
    }

    /// Past this, the guest is told to forget: half of what one process
    /// may have open, and never over a quarter of the Mac's. Held against
    /// all that's open, which no one process's count can be over: the VM's
    /// own needn't be asked.
    public var enough: Int { min(mostPerProcess / 2, most / 4) }
    public var tooMany: Bool { open > enough }
    /// Four fifths of all the Mac may have open: programs start failing soon.
    public var nearlyOut: Bool { open > most / 5 * 4 }
}

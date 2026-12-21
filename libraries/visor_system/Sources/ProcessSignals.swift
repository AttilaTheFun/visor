/// What the server asks of the system about processes by id: the agents of
/// a previous run it ends, the agents and shells of this one it stops.
public protocol ProcessSignals: Sendable {
    /// Asks a process to end (SIGTERM, or the system's like of it).
    func terminate(_ pid: Int32)
    /// Ends a process, with no choice.
    func kill(_ pid: Int32)
    /// Whether a process with this id is running.
    func isRunning(_ pid: Int32) -> Bool
    /// When a process started (seconds since 1970); nil when it isn't
    /// running or the system doesn't say. What tells a process from
    /// another that has reused its id since (RelaunchWatchLock).
    func startTime(of pid: Int32) -> Int?
    /// The command line a process was started with; nil when it cannot be
    /// told.
    func commandLine(of pid: Int32) async -> String?
    /// The folder a process works in now (its current directory), as the
    /// system gives it; nil when it cannot be read (the process has gone,
    /// or isn't this user's to look at).
    func workingDirectory(of pid: Int32) -> String?
    /// Writing to a pipe whose reader has gone fails the write, rather than
    /// ending the server.
    func ignoreBrokenPipes()
}

extension ProcessSignals {
    /// Not said, where a system's signals don't tell it.
    public func startTime(of pid: Int32) -> Int? { nil }
    /// Not read, where a system doesn't tell it.
    public func workingDirectory(of pid: Int32) -> String? { nil }
}

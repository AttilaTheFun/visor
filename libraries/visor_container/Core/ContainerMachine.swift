// A container the backend booted (ContainerBackend).

public protocol ContainerMachine: Sendable {
    /// A process started in it, its output to `process.log`.
    func exec(_ process: ContainerProcessSpec) async throws -> any ContainerMachineProcess
    /// What the guest has cached of files and folders dropped (never what's
    /// open or not written yet): the Mac's files held for them are closed.
    func dropFileCache() async throws
    /// Its main process's status, once it has ended (the container stopped,
    /// or the process died).
    func waitMain() async -> Int32
    /// What the guest hasn't written to its disk yet, written.
    func writeOut() async throws
    /// Every process in it ended at once (KILL), the VM still there.
    func endProcesses() async throws
    /// Stopped: every process in it ended, its disk unmounted, the VM gone.
    /// Throws what of it failed: its disk perhaps not unmounted, or the VM
    /// still there (isGone).
    func stop() async throws
    /// Whether its VM has ended, and so let go of its disk.
    func isGone() async -> Bool
    /// This VM ended at once by the system itself, whatever its guest is
    /// doing: for one whose `stop` failed.
    func cutOff() async throws
}

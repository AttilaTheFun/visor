// A container the backend booted (ContainerBackend).

public protocol ContainerMachine: Sendable {
    /// A process started in it, its output to `process.log`.
    func exec(_ process: ContainerProcessSpec) async throws -> any ContainerMachineProcess
    /// One of Visor's Linux programs (its name in ToolsFolder) run beside the
    /// container, in its VM, with `rights` of its own that nothing in the
    /// container has; its status and what it said, once it has ended.
    /// Static, and never one that a process of the container could write.
    func runBeside(_ program: String, arguments: [String], rights: [String], id: String) async throws -> (status: Int32, said: String)
    /// A setting of the VM's kernel, set by its own init.
    func setKernel(_ name: String, to value: String) async throws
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

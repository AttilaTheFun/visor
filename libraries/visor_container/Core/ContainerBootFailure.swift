// A boot that failed after its VM was made: what went wrong, and the VM,
// which may not have ended, and then still has the disk.

public struct ContainerBootFailure: Error {
    public var cause: any Error
    public var machine: any ContainerMachine

    public init(_ cause: any Error, machine: any ContainerMachine) {
        self.cause = cause
        self.machine = machine
    }
}

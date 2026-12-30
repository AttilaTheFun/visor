// Why the container engine refused, for a person.

import Foundation

public enum ContainerEngineError: Error, Equatable, Sendable, LocalizedError, CustomStringConvertible {
    /// Turned off in Settings.
    case off
    /// This Mac can't run it (why).
    case cannotRun(String)
    /// Its way out failed its check: session starts are refused (what the check said).
    case noEgress(String)
    /// agent-proxy has no relay port.
    case noRelayPort
    /// It isn't running (stopped while asked).
    case notRunning
    /// Its last VM hasn't ended, and may still have the disk.
    case diskInUse
    /// Visor is ending: it isn't started any more.
    case leaving
    /// Too little room on the Visor volume for another disk beside the one
    /// it has (GiB needed, bytes free).
    case noRoom(neededGiB: Int, freeBytes: Int)
    /// A box that wasn't made, and why, for the agent that asked.
    case noBox(String)
    /// A process of that id runs already.
    case duplicateProcess(String)

    public var description: String {
        switch self {
        case .off: "The Sessions container is off in Settings."
        case let .cannotRun(why): "The Sessions container can't run here: \(why)"
        case let .noEgress(why): "The Sessions container has no egress, so sessions aren't started in it: \(why)"
        case .noRelayPort: "agent-proxy has no relay port (agentProxy.relayPort), the container's only way out."
        case .notRunning: "The Sessions container isn't running."
        case .diskInUse:
            "The container's last VM hasn't let go of its disk, so no other is started on it. It ends with Visor: Restart Server in Visor's menu."
        case .leaving: "Visor is ending; the container starts again with it."
        case let .noRoom(needed, free):
            "Another image needs a disk beside the one the container has: \(needed) GiB free on the Visor volume, and "
                + "\(String(format: "%.1f", Double(free) / Double(1 << 30))) GiB is. Free some, or delete an earlier disk in Settings."
        case let .noBox(why): why
        case let .duplicateProcess(id): "A process \(id) runs in the Sessions container already."
        }
    }

    public var errorDescription: String? { description }
}

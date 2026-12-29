// Why an agent's program couldn't be fetched, for a person.

import Foundation

public enum AgentPackageError: Error, Equatable, Sendable, LocalizedError, CustomStringConvertible {
    /// Not a version Visor can ask for.
    case notAVersion(String)
    /// This container takes none, or was started before it could.
    case notHere
    /// Another is being fetched.
    case another
    /// The registry answered with this status, not with what was asked for.
    case answered(Int)
    /// The registry's answer isn't one.
    case unreadable
    /// Signed with a key this Visor doesn't know, or not at all.
    case unknownKey
    /// Its signature doesn't hold.
    case badSignature
    /// The file isn't the one that was signed.
    case wrongFile
    /// An entry of the package's that may not be.
    case refusedEntry(String)
    /// The package ends early, or isn't one.
    case brokenArchive
    /// Bigger than any version is thought to be.
    case tooBig
    /// Not enough room on the Visor volume.
    case noRoom(needed: Int64, free: Int64)
    /// The program isn't in the package.
    case noProgram
    /// The program says another version, or nothing.
    case saysAnother(String)

    public var description: String {
        switch self {
        case let .notAVersion(version): "“\(version)” isn't a version Visor can fetch."
        case .notHere: "This container can't take another version yet: restart it once in Settings."
        case .another: "Another version is being installed: try again once it's done."
        case let .answered(status): "The registry answered \(status)."
        case .unreadable: "The registry's answer can't be read."
        case .unknownKey: "The registry signed it with a key this Visor doesn't know. A newer Visor may."
        case .badSignature: "The registry's signature doesn't hold: nothing was installed."
        case .wrongFile: "The file isn't the one the registry signed: nothing was installed."
        case let .refusedEntry(name): "The package holds something it shouldn't (\(name)): nothing was installed."
        case .brokenArchive: "The package is broken: nothing was installed."
        case .tooBig: "The package is bigger than Visor takes: nothing was installed."
        case let .noRoom(needed, free):
            "It needs \(Self.size(needed)) on the Visor volume, which has \(Self.size(free)) free."
        case .noProgram: "The package doesn't hold the program: nothing was installed."
        case let .saysAnother(said):
            said.isEmpty ? "The new program didn't start: nothing was installed." : "The new program says it is “\(said)”: nothing was installed."
        }
    }

    public var errorDescription: String? { description }

    private static func size(_ bytes: Int64) -> String { "\((max(bytes, 0) + 999_999) / 1_000_000) MB" }
}

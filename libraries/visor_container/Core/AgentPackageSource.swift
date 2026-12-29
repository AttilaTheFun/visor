// How AgentPackageStore reaches the registry: URLSession in the app, a
// stand-in in the tests.

import Foundation

public protocol AgentPackageSource: Sendable {
    /// What's at `url`: a small answer, refused past `limit` bytes.
    func read(_ url: URL, limit: Int) async throws -> Data
    /// Downloads `url` into a new file at `destination`, stopped past `limit` bytes.
    func download(_ url: URL, to destination: URL, limit: Int64) async throws
}

import Foundation

/// GitHub's answer to one of the checks' reads: its status, and its body as
/// JSON (nil when it isn't, or none came: status 0).
struct GitHubAnswer: Equatable, Sendable {
    var status: Int
    var json: GateJSON?
    /// What GitHub said the token may do (`X-OAuth-Scopes`, a classic
    /// token's alone: comma-separated); nil when it said nothing (the App's
    /// token, a fine-grained one, or no answer).
    var scopes: String? = nil

    var ok: Bool { (200..<300).contains(status) }

    subscript(_ path: String...) -> GateJSON? {
        var value = json
        for key in path { value = value?.object?[key] }
        return value
    }
}

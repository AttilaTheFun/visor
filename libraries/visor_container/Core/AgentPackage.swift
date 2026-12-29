// The agents' programs Visor can fetch for a container by itself, newer than
// its image's: Claude Code and Codex, each the one npm package that holds the
// whole program for the container's kind of Linux. Nothing of npm's runs, and
// no script of the package's.

import Foundation

public enum AgentPackage: String, CaseIterable, Codable, Sendable {
    case claude, codex

    /// The registry both are published to.
    public static let registry = URL(string: "https://registry.npmjs.org")!

    /// The package whose latest version is the program's.
    var main: String {
        switch self {
        case .claude: "@anthropic-ai/claude-code"
        case .codex: "@openai/codex"
        }
    }

    /// The package that holds `version` for linux/arm64: Claude Code's is a
    /// package of its own, Codex's a version of the same one.
    func published(_ version: String) -> (name: String, version: String) {
        switch self {
        case .claude: ("@anthropic-ai/claude-code-linux-arm64", version)
        case .codex: ("@openai/codex", version + "-linux-arm64")
        }
    }

    /// The program in the package. Codex finds its own tools (its `rg`, its
    /// sandbox) by where it is, so the whole package is kept.
    public var program: String {
        switch self {
        case .claude: "claude"
        case .codex: "vendor/aarch64-unknown-linux-musl/bin/codex"
        }
    }

    /// What agent-wrapper is told the program's file in.
    var wrapperVariable: String {
        switch self {
        case .claude: "AGENT_WRAPPER_CLAUDE"
        case .codex: "AGENT_WRAPPER_CODEX"
        }
    }

    /// Where the registry tells of `name` at `version` (or a tag: `latest`).
    static func about(_ name: String, _ version: String, registry: URL) -> URL {
        URL(string: registry.absoluteString + "/" + name.replacingOccurrences(of: "/", with: "%2f") + "/" + version)!
    }

    /// Whether `version` is MAJOR.MINOR.PATCH in digits alone: what may name
    /// a folder and an address here.
    public static func isVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { (1...9).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) } }
    }

    /// Whether `version` is newer than `other` (both `isVersion`).
    public static func isNewer(_ version: String, than other: String) -> Bool {
        let (a, b) = (version.split(separator: ".").compactMap { Int($0) }, other.split(separator: ".").compactMap { Int($0) })
        return b.lexicographicallyPrecedes(a)
    }
}

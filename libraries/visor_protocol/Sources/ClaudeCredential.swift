// The Claude credential the Sessions container's agents reach Anthropic with
// (docs/containers.md, "Claude's credential"): a `claude setup-token` token
// (`sk-ant-oat…`), made on the Mac, pasted into Settings › Sessions
// Container, and kept as agent-proxy's secret, which attaches it to each
// request to api.anthropic.com. The containers never see it: their agents
// have `CLAUDE_CODE_OAUTH_TOKEN` set to a placeholder the proxy replaces.

import Foundation

public enum ClaudeCredential {
    /// What every `claude setup-token` token begins with.
    public static let prefix = "sk-ant-oat"
    /// The placeholder the container's agents have for one.
    public static let placeholder = "visor-agent-proxy"

    /// The name the credential kept before there were names goes by.
    public static let defaultName = "default"

    /// Whether `name` may name an account: 1 to 40 ASCII letters, digits,
    /// `-`, `_` and `.`, not beginning with `.`.
    public static func isAccountName(_ name: String) -> Bool {
        (1...40).contains(name.count) && !name.hasPrefix(".")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    /// What a name that isn't one is told.
    public static let nameProblem = "An account's name is 1 to 40 letters, digits, “-”, “_” or “.”."

    /// Why `token` (trimmed) isn't one to keep, or nil: loosely, its shape
    /// alone, one line that begins as setup-token's do.
    public static func problem(_ token: String) -> String? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Paste the token `claude setup-token` printed." }
        guard trimmed.hasPrefix(prefix), !trimmed.contains(where: { $0.isWhitespace }), trimmed.count <= 4096 else {
            return "That isn't a `claude setup-token` token: one begins with \(prefix)."
        }
        return nil
    }
}

// The Sessions container's Claude accounts (docs/containers.md, "Claude's
// credential"): several `claude setup-token` tokens, each under a name, kept
// as agent-proxy's secrets `claude/oauth-token/<name>`; the one named
// `default` is the single `claude/oauth-token` kept before there were names,
// read and written there still. Which is active (the one used while it
// isn't at its limit) and whether agent-proxy fails over to the next at a
// limit are kept beside them, as `claude/accounts`: this, its names alone,
// never a token. agent-proxy reads both again at most once a minute.

import Foundation
import VisorProtocol

/// The accounts' names, which is active, and whether to fail over: never a
/// token.
public struct ClaudeAccounts: Codable, Equatable, Sendable {
    /// The names besides `default`, in the order they were added.
    public var names: [String]
    /// The one preferred; nil (or one not kept): the first.
    public var active: String?
    /// Whether agent-proxy goes on with the next at a limit; nil: on.
    public var failover: Bool?

    public init(names: [String] = [], active: String? = nil, failover: Bool? = nil) {
        self.names = names
        self.active = active
        self.failover = failover
    }

    /// The legacy single credential's name.
    public static let defaultName = ClaudeCredential.defaultName
    /// Where this is kept, among agent-proxy's secrets.
    public static let indexName = "claude/accounts"

    /// The secret `name`'s token is kept as: `default`'s is the legacy
    /// `claude/oauth-token`.
    public static func tokenName(_ name: String) -> String {
        name == defaultName ? AgentProxySettings.claudeTokenName : AgentProxySettings.claudeTokenName + "/" + name
    }

    /// Whether `name` may name one: 1 to 40 ASCII letters, digits, `-`, `_`
    /// and `.`, not beginning with `.`.
    public static func isName(_ name: String) -> Bool { ClaudeCredential.isAccountName(name) }

    /// As kept in `secrets`; none (or unreadable): no names, no choice.
    public static func kept(in secrets: any SecretStore) -> ClaudeAccounts {
        guard case .found(let text) = secrets.lookup(AgentProxySettings.secretKey(indexName)) else { return ClaudeAccounts() }
        return decoded(text)
    }

    /// `text` read as one; what can't be: none.
    public static func decoded(_ text: String) -> ClaudeAccounts {
        guard let read = try? JSONDecoder().decode(ClaudeAccounts.self, from: Data(text.utf8)) else { return ClaudeAccounts() }
        var names: [String] = []
        for name in read.names where isName(name) && name != defaultName && !names.contains(name) { names.append(name) }
        return ClaudeAccounts(names: names, active: read.active, failover: read.failover)
    }

    /// Kept in `secrets`.
    public func keep(in secrets: any SecretStore) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let text = (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
        secrets.set(AgentProxySettings.secretKey(Self.indexName), text)
    }

    /// The names in their order: `default` first, when `hasDefault` (its
    /// token kept), then the rest.
    public func listed(hasDefault: Bool) -> [String] {
        (hasDefault ? [Self.defaultName] : []) + names
    }

    /// `listed`, the active one first (the preferred), the rest in their
    /// order after it: the order agent-proxy tries them in.
    public static func preferredOrder(_ listed: [String], active: String?) -> [String] {
        guard let active, let index = listed.firstIndex(of: active) else { return listed }
        var ordered = listed
        ordered.remove(at: index)
        return [active] + ordered
    }

    /// Whether to fail over, given how many there are: on by default with
    /// two or more.
    public func failsOver(count: Int) -> Bool { count >= 2 && failover != false }
}

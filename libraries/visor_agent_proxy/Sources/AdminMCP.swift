// The admin container's calls through the MCP pass-through
// (docs/containers.md, "Nimbus as the admin"). A container agent's call is
// known by its own token (NativeMCPProxy's agentSession); the server says
// besides whether that token's agent is one it started in the admin
// container for a session placed there now (`isAdmin`: never what the guest
// says). Such a call to one of `endpoints` (Nimbus's) goes on with the admin
// key (`key`, read on this computer from the data protection keychain, never
// the guest's) in place of the endpoint's own Authorization, and each of its
// tool calls is given to `called` once answered, for the admin trail: the
// tool's name and the answer's status, never its arguments (a secret's value
// goes as one). Without the key, the call goes on as any container agent's,
// with the endpoint's own credentials.

import Foundation

/// The admin container's calls to its MCP servers.
public struct AdminMCP: Sendable {
    /// The servers (`/mcp/<name>`) the admin key is for.
    public let endpoints: Set<String>
    /// Whether a container agent's token is an admin container agent's.
    public let isAdmin: @Sendable (_ token: String) async -> Bool
    /// The admin key now (nil: none kept).
    public let key: @Sendable () -> String?
    /// Each admin call, once answered.
    public let called: @Sendable (AdminMCPCall) -> Void

    public init(endpoints: Set<String> = ["nimbus"], isAdmin: @escaping @Sendable (String) async -> Bool,
                key: @escaping @Sendable () -> String?, called: @escaping @Sendable (AdminMCPCall) -> Void) {
        self.endpoints = endpoints
        self.isAdmin = isAdmin
        self.key = key
        self.called = called
    }
}

/// One admin call through the pass-through, as the trail keeps it.
public struct AdminMCPCall: Equatable, Sendable {
    /// The session its token acts as.
    public var session: String
    /// The server it went to (`nimbus`).
    public var endpoint: String
    /// Its tools called (`tools/call`'s names), in order; empty for a call of
    /// no tool (initialize, tools/list), which isn't given to the trail.
    public var tools: [String]
    /// The answer's HTTP status; 0 for none.
    public var status: Int

    public init(session: String, endpoint: String, tools: [String], status: Int) {
        self.session = session
        self.endpoint = endpoint
        self.tools = tools
        self.status = status
    }

    /// As the trail says it.
    public var summary: String { "\(endpoint): \(tools.joined(separator: ", ")) → \(status)" }

    /// The tools a JSON-RPC body (a message or a batch) calls: each
    /// `tools/call`'s name alone; "(unreadable)" for a body that can't be read.
    static func tools(in body: Data) -> [String] {
        guard !body.isEmpty else { return [] }
        let parsed = try? JSONSerialization.jsonObject(with: body)
        let messages = (parsed as? [String: Any]).map { [$0] } ?? (parsed as? [Any])?.compactMap { $0 as? [String: Any] }
        guard let messages else { return ["(unreadable)"] }
        return messages.compactMap { message in
            guard message["method"] as? String == "tools/call" else { return nil }
            return ((message["params"] as? [String: Any])?["name"] as? String).map(NativeMCPProxy.shownTool) ?? "(unnamed)"
        }
    }
}

extension NativeMCPProxy {
    /// A tool's name as the trail shows it: letters, digits, `_` and `-`, at most 64.
    static func shownTool(_ name: String) -> String {
        String(name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }.prefix(64))
    }

    /// An HTTP answer's status, from its first bytes; 0 when they aren't one.
    static func status(of first: Data) -> Int {
        let line = String(decoding: first.prefix(32), as: UTF8.self)
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/") else { return 0 }
        return Int(parts[1]) ?? 0
    }
}

/// What the server gives agent-proxy for its admin calls (AgentProxyHost
/// adds the key, read from its secrets: AgentProxySettings.adminNimbusKeyName).
public struct AdminMCPCallers: Sendable {
    public let isAdmin: @Sendable (_ token: String) async -> Bool
    public let called: @Sendable (AdminMCPCall) -> Void

    public init(isAdmin: @escaping @Sendable (String) async -> Bool, called: @escaping @Sendable (AdminMCPCall) -> Void) {
        self.isAdmin = isAdmin
        self.called = called
    }
}

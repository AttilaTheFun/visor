// agent-proxy's entries of a server, as Settings shows and changes them
// (VisorServer+AgentProxyEntries): listed, one set (its url, its auth header
// and token's name, whether it's an MCP server; a new one made), and one taken
// out, each an admin's call and live in the server's proxy. A token's value is
// never here: `agent-proxy secret-set` keeps it.

import VisorProtocol
import VisorServices

extension VisorAgentServer {
    /// Its entries.
    public func agentProxyEntries() async throws -> [AgentProxyEntryInfo] {
        try Self.entries(from: try await entryCall("GET", "/agent-proxy/entries", body: ""))
    }

    /// The entry `name` with `url` and `mcp`, its auth where `header` and
    /// `token` are given, and where it applies where `containers` are (each
    /// left as it is where they aren't), read-only under `readingPaths`
    /// where those are given; made if there's none: as it is after.
    public func setAgentProxyEntry(_ name: String, url: String, mcp: Bool, header: String? = nil, token: String? = nil, prefix: String? = nil,
                                   containers: [String]? = nil, readingPaths: [String]? = nil) async throws -> AgentProxyEntryInfo {
        var fields: [String: JSONValue] = ["url": .string(url), "mcp": .bool(mcp)]
        if let header, let token, !header.isEmpty, !token.isEmpty {
            var auth: [String: JSONValue] = ["header": .string(header), "token": .string(token)]
            if let prefix, !prefix.isEmpty { auth["prefix"] = .string(prefix) }
            fields["auth"] = .object(auth)
        }
        if let readingPaths {
            fields["readOnly"] = .bool(true)
            fields["paths"] = .array(readingPaths.map { .string($0) })
        }
        if let containers { fields["containers"] = .array(containers.map { .string($0) }) }
        let text = try await entryCall("PUT", "/agent-proxy/entries/" + Self.escape(name), body: JSONValue.object(fields).encoded())
        guard let entry = parseJSON(text).flatMap(AgentProxyEntryInfo.init(json:)) else {
            throw AgentServerError.message(Self.said(text) ?? "The server didn't say the entry back")
        }
        return entry
    }

    /// The sessions the MCP entry `name` is for, by id; nil: every one of its
    /// containers. Naming more is taken from the owner alone.
    public func setAgentProxyEntry(_ name: String, sessions: [String]?) async throws {
        let list: JSONValue = sessions.map { .array($0.map { .string($0) }) } ?? .null
        _ = try await entryCall("PUT", "/agent-proxy/entries/" + Self.escape(name), body: JSONValue.object(["sessions": list]).encoded())
    }

    /// The mark of the MCP entry `name`, which an admin session added, taken
    /// off: its calls may reach the server's computer itself. The owner's alone.
    public func allowOwnComputer(agentProxyEntry name: String) async throws {
        _ = try await entryCall("PUT", "/agent-proxy/entries/" + Self.escape(name), body: JSONValue.object(["elsewhereOnly": .bool(false)]).encoded())
    }

    /// Whether the MCP entry `name`'s server answers now: how many tools it
    /// gives agents, or why it can't be used.
    public func checkAgentProxyEntry(_ name: String) async throws -> AgentProxyEntryCheck {
        let text = try await entryCall("POST", "/agent-proxy/entries/" + Self.escape(name) + "/check", body: "")
        guard let check = parseJSON(text).flatMap(AgentProxyEntryCheck.init(json:)) else {
            throw AgentServerError.message(Self.said(text) ?? "The server didn't say whether it answers")
        }
        return check
    }

    /// The idle sessions whose agents don't have the MCP entry `name` yet
    /// started again, so they do.
    public func restartForAgentProxyEntry(_ name: String) async throws {
        _ = try await entryCall("POST", "/agent-proxy/entries/" + Self.escape(name) + "/restart", body: "")
    }

    /// The entry `name` taken out: the ones left.
    public func removeAgentProxyEntry(_ name: String) async throws -> [AgentProxyEntryInfo] {
        try Self.entries(from: try await entryCall("DELETE", "/agent-proxy/entries/" + Self.escape(name), body: ""))
    }

    /// Why this computer's pass-through would refuse its native sessions'
    /// MCP endpoints, one line each (`problem` in `GET /api/mcp`); none when
    /// it wouldn't.
    public func nativeMCPProblems() async throws -> [String] {
        Self.problems(from: try await entryCall("GET", "/mcp", body: ""))
    }

    static func problems(from text: String) -> [String] {
        (parseJSON(text)?["endpoints"].array ?? []).compactMap { $0["problem"].string }
    }

    private func entryCall(_ method: String, _ path: String, body: String) async throws -> String {
        do {
            return try await callText(method, path, body: body)
        } catch {
            if let answer = VisorHost.http?.body(of: error), let said = Self.said(answer) { throw AgentServerError.message(said) }
            throw error
        }
    }

    static func entries(from text: String) throws -> [AgentProxyEntryInfo] {
        guard let list = parseJSON(text)?["entries"].array else {
            throw AgentServerError.message(Self.said(text) ?? "The server said nothing of its entries")
        }
        return list.compactMap(AgentProxyEntryInfo.init(json:))
    }
}

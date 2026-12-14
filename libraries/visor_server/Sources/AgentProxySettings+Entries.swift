// agent-proxy's entries (docs/agent-proxy-host-rules.md): a plain forward
// proxy's configuration. Each entry is a URL whose host (and port) a
// container's requests are matched on, an auth header put on each one (its
// token from the keychain, read at each request), and which containers it's
// for; an entry marked `mcp` is also an MCP server the agents are told of, by
// its name, at its URL. Nothing here knows any one server: each is an entry
// the person added. The relay reads them from settings.json at each request
// it proxies (AgentProxyHost.entries), so an edit applies to the next one.

import Foundation

extension AgentProxySettings {
    public struct Entry: Codable, Equatable, Sendable {
        /// Its name: an MCP server's in the agents' config (tools are
        /// `mcp__<name>__<tool>`), and the entry's in the API.
        public var name: String
        /// What it's for: its scheme, host and port are what requests are
        /// matched on, and, for an MCP server, where agents call it.
        public var url: String
        /// The header put on each request to its host; none: the host is let
        /// through as it is.
        public var auth: Auth?
        /// Listed to the agents as an MCP server.
        public var mcp: Bool
        /// The containers it applies to: `sessions`, `admin`, or both.
        public var containers: [String]

        public struct Auth: Codable, Equatable, Sendable {
            /// The header's name (`Authorization`, `API_KEY`).
            public var header: String
            /// The keychain item its value is (`agent-proxy/<token>`), set with
            /// `agent-proxy secret-set <token>`.
            public var token: String
            /// Put before the token (`Bearer`); none: the token alone.
            public var prefix: String?
            /// A header that carries the calling session's id, so the server
            /// knows whose call it is; none: none. A guest's own is replaced.
            public var sessionHeader: String?

            public init(header: String, token: String, prefix: String? = nil, sessionHeader: String? = nil) {
                self.header = header
                self.token = token
                self.prefix = prefix
                self.sessionHeader = sessionHeader
            }

            /// The header's value for `token`'s value.
            public func value(_ secret: String) -> String { prefix.map { "\($0) \(secret)" } ?? secret }
        }

        public static let sessionsContainer = "sessions"
        public static let adminContainer = "admin"
        public static let allContainers = [sessionsContainer, adminContainer]

        public init(name: String, url: String, auth: Auth? = nil, mcp: Bool = false, containers: [String] = Entry.allContainers) {
            self.name = name
            self.url = url
            self.auth = auth
            self.mcp = mcp
            self.containers = containers
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            url = try c.decode(String.self, forKey: .url)
            auth = try c.decodeIfPresent(Auth.self, forKey: .auth)
            mcp = try c.decodeIfPresent(Bool.self, forKey: .mcp) ?? false
            containers = try c.decodeIfPresent([String].self, forKey: .containers) ?? Self.allContainers
        }

        /// Where its requests go: its URL's host (lower-cased) and port (its
        /// scheme's when none: 80 or 443); nil for a URL with no host.
        public var destination: (host: String, port: Int, tls: Bool)? {
            guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
            let tls = scheme == "https"
            return (host, parts.port ?? (tls ? 443 : 80), tls)
        }

        /// Whether it's for the container of relay lease `lease`.
        public func applies(toLease lease: String) -> Bool {
            switch lease {
            case AgentProxySettings.sessionsLease: containers.contains(Self.sessionsContainer)
            case AgentProxySettings.adminLease: containers.contains(Self.adminContainer)
            default: false
            }
        }

        /// Why it can't be an entry, for a person; nil when it can.
        public var problem: String? {
            if let why = Self.nameProblem(name) { return why }
            guard destination != nil else { return "\(name)'s url must be an http:// or https:// address with a host, not \(url.isEmpty ? "nothing" : url)." }
            if let auth {
                if destination?.tls == true {
                    return "\(name)'s auth is for an http:// url for now: an https one's is put on with agent-proxy's own TLS, which comes next."
                }
                if !Self.isHeaderName(auth.header) { return "\(name)'s header \(auth.header) isn't a header's name (letters, digits, - and _)." }
                if AgentProxySettings.importableName(auth.token) == nil {
                    return "\(name)'s token \(auth.token) isn't a name a secret can be kept under (agent-proxy secret-set's)."
                }
                if let prefix = auth.prefix, prefix.isEmpty || prefix.contains(where: { $0.isWhitespace || $0.isNewline }) {
                    return "\(name)'s prefix must be one word (Bearer), not \(prefix)."
                }
                if let session = auth.sessionHeader, !Self.isHeaderName(session) {
                    return "\(name)'s session header \(session) isn't a header's name."
                }
            }
            if containers.isEmpty || containers.contains(where: { !Self.allContainers.contains($0) }) {
                return "\(name)'s containers are sessions and/or admin."
            }
            return nil
        }

        /// Why `name` can't name an entry, or nil: lower-case letters, digits,
        /// - and _, starting with a letter, as an MCP server's name in an
        /// agent's config takes it.
        public static func nameProblem(_ name: String) -> String? {
            let allowed = name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-" || $0 == "_") }
            guard !name.isEmpty, name.count <= 63, allowed, name.first?.isLetter == true else {
                return "An entry's name is lower-case letters, digits, - and _, starting with a letter: not \(name.isEmpty ? "nothing" : name)."
            }
            if name == "visor" { return "visor is Visor's own MCP server, built in." }
            return nil
        }

        static func isHeaderName(_ name: String) -> Bool {
            !name.isEmpty && name.count <= 64 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }

    /// The entries with auth for `host`:`port`, for the container of
    /// `lease`: each puts its header on (one for the Sessions container and
    /// both, another for the admin container alone, say).
    public func entries(host: String, port: Int, lease: String) -> [Entry] {
        let host = host.lowercased()
        return entries.filter { entry in
            guard entry.auth != nil, let destination = entry.destination else { return false }
            return destination.host == host && destination.port == port && entry.applies(toLease: lease)
        }
    }

    /// Whether some entry is for `host`:`port`: one its relay lets through, as
    /// an `egressAllow` destination is.
    public func lists(host: String, port: Int) -> Bool {
        let host = host.lowercased()
        return entries.contains { $0.destination.map { $0.host == host && $0.port == port } ?? false }
    }

    /// The MCP servers the container of `lease` is told of: each MCP entry
    /// for it, by name, at its URL.
    public func mcpServers(forLease lease: String) -> [String: String] {
        var servers: [String: String] = [:]
        for entry in entries where entry.mcp && entry.applies(toLease: lease) { servers[entry.name] = entry.url }
        return servers
    }

    /// These settings with `entry` in place of the one of its name, or added.
    public func setting(_ entry: Entry) -> AgentProxySettings {
        var settings = self
        if let index = settings.entries.firstIndex(where: { $0.name == entry.name }) {
            settings.entries[index] = entry
        } else {
            settings.entries.append(entry)
        }
        return settings
    }

    /// These settings without the entry `name`; nil when there's none.
    public func removing(entry name: String) -> AgentProxySettings? {
        guard entries.contains(where: { $0.name == name }) else { return nil }
        var settings = self
        settings.entries.removeAll { $0.name == name }
        return settings
    }
}

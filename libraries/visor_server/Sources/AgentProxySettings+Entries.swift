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
        /// Plain headers put on with it (an upstream's of before, say).
        public var headers: [String: String]
        /// An MCP entry's tools no session is given (the pass-through keeps them back).
        public var withheldTools: [String]
        /// Where a container's agents reach an MCP entry's own URLs (its grants'),
        /// sent as X-Forwarded-Host by the pass-through; none: none.
        public var containerHost: String?
        /// Listed to the agents as an MCP server.
        public var mcp: Bool
        /// Reads alone (GET and HEAD) go to its host: any other request is
        /// refused by the relay, and nothing of it sent on (a cache whose
        /// writers are elsewhere, say).
        public var readOnly: Bool
        /// The paths a read-only entry's requests may be under, by whole
        /// segments ("/ac" is /ac and /ac/…, never /account); none: its url's.
        public var paths: [String]
        /// Whether a read-only entry's requests may carry a query.
        public var query: Bool
        /// Where it applies: the containers `sessions` and `admin`, and,
        /// for an MCP entry, `mac`, the sessions run on this computer itself.
        public var containers: [String]
        /// An MCP entry's sessions, by id, where the owner named them: the
        /// pass-through refuses any other, one made or moved in later too.
        /// Nil: every session of its containers.
        public var sessions: [String]?
        /// Its calls never go to this computer itself, whatever its name leads
        /// to by then: set on one an admin session added, for the owner alone
        /// to take off.
        public var elsewhereOnly: Bool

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
        /// The sessions run on this computer itself, in no container: an MCP
        /// entry's tools are among theirs (VisorServer+NativeMCPEntries).
        public static let thisComputer = "mac"
        public static let allPlaces = allContainers + [thisComputer]

        public init(name: String, url: String, auth: Auth? = nil, headers: [String: String] = [:], mcp: Bool = false,
                    containers: [String] = Entry.allContainers, withheldTools: [String] = [], containerHost: String? = nil,
                    readOnly: Bool = false, paths: [String] = [], query: Bool = false, sessions: [String]? = nil, elsewhereOnly: Bool = false) {
            self.name = name
            self.elsewhereOnly = elsewhereOnly
            self.sessions = sessions
            self.readOnly = readOnly
            self.paths = paths
            self.query = query
            self.url = url
            self.auth = auth
            self.headers = headers
            self.withheldTools = withheldTools
            self.containerHost = containerHost
            self.mcp = mcp
            self.containers = containers
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            url = try c.decode(String.self, forKey: .url)
            auth = try c.decodeIfPresent(Auth.self, forKey: .auth)
            headers = try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
            withheldTools = try c.decodeIfPresent([String].self, forKey: .withheldTools) ?? []
            containerHost = try c.decodeIfPresent(String.self, forKey: .containerHost)
            mcp = try c.decodeIfPresent(Bool.self, forKey: .mcp) ?? false
            containers = try c.decodeIfPresent([String].self, forKey: .containers) ?? Self.allContainers
            readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
            paths = try c.decodeIfPresent([String].self, forKey: .paths) ?? []
            query = try c.decodeIfPresent(Bool.self, forKey: .query) ?? false
            sessions = try c.decodeIfPresent([String].self, forKey: .sessions)
            elsewhereOnly = try c.decodeIfPresent(Bool.self, forKey: .elsewhereOnly) ?? false
        }

        /// Where its requests go: its URL's host (lower-cased) and port (its
        /// scheme's when none: 80 or 443); nil for a URL with no host.
        public var destination: (host: String, port: Int, tls: Bool)? {
            guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
            let tls = scheme == "https"
            return (host, parts.port ?? (tls ? 443 : 80), tls)
        }

        /// The server at `url` as two are told apart: its host, in one
        /// spelling, and its port; nil for a URL with no host.
        public static func server(at url: String) -> String? {
            guard let there = Entry(name: "", url: url).destination else { return nil }
            return (there.host.hasSuffix(".") ? String(there.host.dropLast()) : there.host) + ":\(there.port)"
        }

        /// The address on this computer itself a read-only entry was given
        /// (`http://127.0.0.1:<port>`, `localhost` or `[::1]`): one the
        /// containers reach, at that port alone, by `guestHost`. Nil for any
        /// other entry, whose requests never go to this computer's own.
        public var onThisComputer: (host: String, port: Int)? {
            guard readOnly, let destination, !destination.tls else { return nil }
            switch destination.host {
            case "127.0.0.1", "localhost": return ("127.0.0.1", destination.port)
            case "[::1]", "::1": return ("::1", destination.port)
            default: return nil
            }
        }

        /// The name containers reach `onThisComputer` by, at the same port
        /// (their own 127.0.0.1 is the container).
        public var guestHost: String { "\(name).agent.internal" }

        /// The paths a read-only entry's requests may be under: every one
        /// when its url says none either.
        public var readablePaths: [String] {
            if !paths.isEmpty { return paths }
            let path = URLComponents(string: url)?.path ?? ""
            return path.isEmpty || path == "/" ? [] : [path]
        }

        /// Whether it's for the container of relay lease `lease`.
        public func applies(toLease lease: String) -> Bool {
            switch lease {
            case AgentProxySettings.sessionsLease: containers.contains(Self.sessionsContainer)
            case AgentProxySettings.adminLease: containers.contains(Self.adminContainer)
            default: false
            }
        }

        /// Whether it's for the admin container and nowhere else: each tool called there goes to the admin trail.
        public var isForAdminAlone: Bool { !containers.isEmpty && containers.allSatisfy { $0 == Self.adminContainer } }

        /// Why it can't be an entry, for a person; nil when it can.
        public var problem: String? {
            if let why = Self.nameProblem(name) { return why }
            guard let destination else { return "\(name)'s url must be an http:// or https:// address with a host, not \(url.isEmpty ? "nothing" : url)." }
            if destination.host == "github.com" || destination.host.hasSuffix(".github.com") || destination.host.hasSuffix(".githubusercontent.com") {
                return "\(name): GitHub's hosts are the GitHub gate's, not an entry's."
            }
            if destination.host == "api.anthropic.com" || destination.host.hasSuffix(".api.anthropic.com") {
                return "\(name): Anthropic's API is agent-proxy's, with the Claude credential, not an entry's."
            }
            if !destination.tls, destination.port == 443 {
                return "\(name): an http:// url on port 443 isn't taken: give https://, or another port."
            }
            for (header, value) in headers {
                if !Self.isHeaderName(header) { return "\(name)'s header \(header) isn't a header's name (letters, digits, - and _)." }
                if Self.reservedHeaders.contains(header.lowercased()) { return "\(name)'s header \(header) is the request's own: an entry doesn't set it." }
                if value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) { return "\(name)'s header \(header) has a line break in its value." }
            }
            if let auth {
                if destination.tls, Self.isAddress(destination.host) {
                    return "\(name): an https url with auth names its host, not an address: agent-proxy's certificates are for names alone."
                }
                if !Self.isHeaderName(auth.header) { return "\(name)'s header \(auth.header) isn't a header's name (letters, digits, - and _)." }
                if Self.reservedHeaders.contains(auth.header.lowercased()) { return "\(name)'s header \(auth.header) is the request's own: an entry doesn't set it." }
                if !Self.isEntryToken(auth.token) {
                    return "\(name)'s token is entries/<name>, mcp/<server>/<header> or admin/<server>/authorization, not \(auth.token)."
                }
                if auth.token.hasPrefix("admin/"), containers != [Self.adminContainer] {
                    return "\(name)'s token \(auth.token) is the admin container's: the entry is for the admin container alone."
                }
                if let prefix = auth.prefix, prefix.isEmpty || prefix.unicodeScalars.contains(where: { $0.properties.isWhitespace }) {
                    return "\(name)'s prefix must be one word (Bearer), not \(prefix)."
                }
                if let session = auth.sessionHeader, !Self.isHeaderName(session) || Self.reservedHeaders.contains(session.lowercased()) {
                    return "\(name)'s session header \(session) isn't a header's name."
                }
            }
            if readOnly, mcp { return "\(name): an MCP server's calls are all POST, so its entry can't be read-only." }
            // Without auth its host's connections are tunnels, whose requests nobody reads.
            if readOnly, auth == nil { return "\(name): a read-only entry needs a token. Without one Visor can't see its requests, to hold them to reading." }
            if !readOnly, !paths.isEmpty || query { return "\(name): paths and query are a read-only entry's." }
            if let wrong = readablePaths.first(where: { !Self.isPlainPath($0) }) {
                return "\(name)'s path \(wrong) isn't a plain one: /name, or /name/name, of letters, digits, - . _ and ~."
            }
            if onThisComputer != nil {
                if readablePaths.isEmpty { return "\(name) is on this computer itself: say which paths agents may read there (/files, say)." }
                if ["mcp", "openrouter"].contains(name) || name.contains("_") || name.hasSuffix("-") {
                    return "\(name) can't be reached by containers as \(guestHost): give it another name, of letters, digits and -."
                }
            }
            if let containerHost, containerHost.isEmpty || containerHost.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "/" })
                || containerHost.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) {
                return "\(name)'s containerHost is a host and port (nimbus.agent.internal:7480), not \(containerHost)."
            }
            if withheldTools.contains(where: { $0.isEmpty || $0.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) }) {
                return "\(name)'s withheld tools are tools' names."
            }
            if containers.isEmpty || containers.contains(where: { !Self.allPlaces.contains($0) }) {
                return "\(name)'s containers are sessions, admin and/or mac (the sessions on this computer itself)."
            }
            if containers.contains(Self.thisComputer), mcp, !MCPEndpoint.validName(name) {
                return "\(name) is too long a name for the sessions on this computer itself (mac): at most 24, without __."
            }
            if let sessions {
                if !mcp { return "\(name): only an MCP server can be for named sessions: a plain address's requests don't say which session they're from." }
                if containers.contains(Self.thisComputer) {
                    return "\(name): a list of sessions is for the containers' alone: switch off the sessions on this computer itself (mac) first."
                }
                if sessions.contains(where: { $0.isEmpty || $0.contains(where: { $0.isWhitespace || $0.isNewline }) }) { return "\(name)'s sessions are sessions' ids." }
            }
            if containers.contains(Self.thisComputer), !mcp {
                return "\(name): only an MCP server is for the sessions on this computer itself (mac): their other requests don't go through the proxy."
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

        /// Whether `token` is one an entry may name: `entries/<name>`,
        /// `mcp/<server>/<header>` or `admin/<server>/authorization`; never
        /// the GitHub gate's, the Claude credentials or the App's key.
        static func isEntryToken(_ token: String) -> Bool {
            guard AgentProxySettings.importableName(token) == token else { return false }
            let parts = token.split(separator: "/", omittingEmptySubsequences: false)
            switch parts.first {
            case "entries": return parts.count == 2
            case "mcp": return parts.count == 3
            case "admin": return parts.count == 3 && parts[2] == "authorization"
            default: return false
            }
        }

        /// Whether `host` is, or could be read as, an IP address rather than a
        /// name: IPv6's colons, or any label an IPv4 address could be read from
        /// (`10`, `0x7f`, `017`: `2130706433` and `0x7f.0.0.1` are addresses to
        /// some resolvers). agent-proxy's entries' authority signs for neither.
        static func isAddress(_ host: String) -> Bool {
            if host.contains(":") || host.hasPrefix("[") { return true }
            // Its last label (a trailing dot aside) a number: read as IPv4 by URL parsers and resolvers (AgentProxyCA.isIPv4Literal).
            let trimmed = host.hasSuffix(".") ? String(host.dropLast()) : host
            guard let last = trimmed.split(separator: ".", omittingEmptySubsequences: false).last, !last.isEmpty else { return false }
            let lower = last.lowercased()
            return lower.hasPrefix("0x") ? lower.dropFirst(2).allSatisfy(\.isHexDigit) : lower.allSatisfy { $0.isASCII && $0.isNumber }
        }

        /// Whether `path` is one a read-only entry may have: read one way
        /// alone, by any server.
        static func isPlainPath(_ path: String) -> Bool {
            let segments = path.split(separator: "/", omittingEmptySubsequences: false)
            guard segments.count >= 2, segments[0].isEmpty else { return false }
            return segments.dropFirst().allSatisfy { segment in
                !segment.isEmpty && segment != "." && segment != ".."
                    && segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._~".contains($0)) }
            }
        }

        /// Header names an entry never sets: the request's own framing and
        /// host, which the relay keeps (Host would go twice on the plain path).
        static let reservedHeaders: Set<String> = ["host", "content-length", "transfer-encoding"]

        static func isHeaderName(_ name: String) -> Bool {
            !name.isEmpty && name.count <= 64 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }

    /// The entries with auth for `host`:`port`, for the container of
    /// `lease`, as the relay puts them on: never an MCP entry's, which the
    /// pass-through alone serves (its withheld tools, its session header).
    public func entries(host: String, port: Int, lease: String) -> [Entry] {
        let host = host.lowercased()
        // An MCP entry's host:port is the pass-through's alone: no other entry's credential goes there by the relay.
        guard !servesMCP(host: host, port: port) else { return [] }
        return entries.filter { entry in
            guard !entry.mcp, entry.auth != nil, let destination = entry.destination else { return false }
            // One on this computer itself is reached by its containers' name alone.
            if let here = entry.onThisComputer { return host == entry.guestHost && port == here.port && entry.applies(toLease: lease) }
            return destination.host == host && destination.port == port && entry.applies(toLease: lease)
        }
    }

    /// Whether some entry the relay serves (not an MCP one), with auth or
    /// without, is for `host`:`port` (and for the container of `lease`, where
    /// given): one its relay lets through, as an `egressAllow` destination is.
    public func lists(host: String, port: Int, lease: String? = nil) -> Bool {
        let host = host.lowercased()
        return !servesMCP(host: host, port: port) && entries.contains { entry in
            guard !entry.mcp, entry.onThisComputer == nil, let destination = entry.destination, destination.host == host, destination.port == port else { return false }
            return lease.map { entry.applies(toLease: $0) } ?? true
        }
    }

    /// Why `entry` can't sit beside the others (`entries` but its own name):
    /// an MCP entry's host:port is the pass-through's alone, so no other
    /// entry, with auth or without, may share it, and an MCP entry may not
    /// take one another entry has. Nil when it can.
    public func clash(_ entry: Entry) -> String? {
        guard let mine = entry.destination else { return nil }
        if entry.onThisComputer != nil, dialIns.contains(where: { $0.name == entry.name && $0.port == mine.port }) {
            return "\(entry.guestHost):\(mine.port) is a dial-in's already: give the entry another name."
        }
        // An upstream of its name is served in the entry's place, with no list looked at.
        if entry.sessions != nil, mcp?.upstreams.contains(where: { $0.name == entry.name }) == true {
            return "\(entry.name) is also an upstream in settings.json, which has no list of sessions: take that out first."
        }
        for other in entries where other.name != entry.name && other.mcp != entry.mcp {
            guard let theirs = other.destination, theirs.host == mine.host, theirs.port == mine.port else { continue }
            let mcp = entry.mcp ? entry.name : other.name
            return "\(mine.host):\(mine.port) is the MCP entry \(mcp)'s, served by the pass-through alone: no other entry may share it."
        }
        return nil
    }

    /// Whether an MCP entry is at `host`:`port`.
    func servesMCP(host: String, port: Int) -> Bool {
        let host = host.lowercased()
        return entries.contains { $0.mcp && ($0.destination.map { $0.host == host && $0.port == port } ?? false) }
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

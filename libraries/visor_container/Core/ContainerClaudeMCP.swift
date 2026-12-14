// The Sessions container's Claude told of agent-proxy's MCP pass-through
// (docs/containers.md, "MCP in the container"; 0.72.1): of the servers it
// passes on, those a container's agents are given (`served`: Nimbus's
// alone, Logan, 25 Nov 2026; gh there is the gh CLI through the GitHub gate,
// oss is retired, Shireworks' is Nimbus's now), each at
// `http://mcp.agent.internal/mcp/<name>`, the relay's dial-in to the
// pass-through. agent_protocol's wrapper starts its Claude with Visor's own
// server alone (`--mcp-config`, "visor"), and a job can't add to it; so these
// go where every Claude in the container reads them: its user MCP servers,
// `mcpServers` in its Claude folder's `.claude.json` (`<Sessions>/.claude`,
// CLAUDE_CONFIG_DIR), where Shireworks' `shireworks` entry was. Written at
// each boot, before the guest runs anything, so no Claude there writes the
// file meanwhile; and only when it changes.
//
// No entry holds a credential: each has a headersHelper,
// `visor-agent-host mcp-headers`, which asks the agent's own wrapper for its
// headers (a fresh token of the agent's, for MCP alone) each time Claude
// connects, and again when a server answers 401. An entry of Visor's is one
// with that helper: set by its name over whatever was there, and taken out
// once the pass-through no longer serves it. The rest of the file, and every
// other entry, is left as it was.
//
// agent-proxy's MCP entries (docs/agent-proxy-host-rules.md) are written
// beside them (`direct`): each by its name at its own URL, called straight
// through the relay, which puts the entry's credential on as the call leaves;
// so such an entry has no headersHelper (the agent's token never goes to a
// server outside), only Visor's mark, `X-Visor-Entry`, which the relay takes
// off. An entry of either kind is Visor's, and taken out when it's no longer
// given. Of the pass-through's servers, `served` alone; of the entries, all.

import Foundation
import VisorAgentProxy

public struct ContainerClaudeMCP: Equatable, Sendable {
    /// The container's Claude folder (CLAUDE_CONFIG_DIR), at the same path
    /// on the Mac as in the guest.
    public var folder: String
    /// The pass-through's servers its agents are given, each name's URL in
    /// the guest: of those given, `served` alone.
    public let servers: [String: String]
    /// The MCP entries its agents are told of, each name's URL: called
    /// straight, the relay adding the credential.
    public let direct: [String: String]
    /// Every other entry taken out too, not only Visor's own no longer
    /// served: the admin container's, whose MCP servers are Visor's alone.
    public var strict = false

    /// The servers a container's agents are given, whatever else the
    /// pass-through serves: the pass-through's own list
    /// (NativeMCPProxy.containerServers), which refuses them any other.
    public static let served = NativeMCPProxy.containerServers

    /// `servers`: what the pass-through serves, each at its URL; only
    /// `served` of them are kept.
    public init(folder: String, servers: [String: String], direct: [String: String] = [:], strict: Bool = false) {
        self.folder = folder
        // An entry of a name takes the place of the pass-through's of that name.
        self.servers = servers.filter { Self.served.contains($0.key) && direct[$0.key] == nil }
        self.direct = direct
        self.strict = strict
    }

    /// The header that marks an entry's server as Visor's (taken off by the relay).
    public static let entryMark = "X-Visor-Entry"


    /// What each entry's headers come from, in the guest.
    public static let headersHelper = ContainerEngine.toolsInGuest + "/visor-agent-host mcp-headers"

    /// The file: Claude's own, in its folder.
    public var file: URL { URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(".claude.json") }

    /// `servers` written into the file (made, 0600, where there's none),
    /// when that changes it; said in the log. One that isn't a JSON object
    /// is left as it is.
    public func write(log: (String) -> Void) {
        let files = FileManager.default
        let exists = files.fileExists(atPath: file.path)
        var config: [String: Any] = [:]
        if exists {
            guard let data = try? Data(contentsOf: file), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                log("container: \(file.path) isn't a JSON object: the MCP pass-through's servers aren't put in it")
                return
            }
            config = object
        }
        guard let merged = Self.merged(config, servers: servers, direct: direct, strict: strict) else { return }
        let staged = file.deletingLastPathComponent().appendingPathComponent(".claude.json.visor-\(UUID().uuidString.prefix(8))")
        do {
            let data = try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try files.createDirectory(atPath: folder, withIntermediateDirectories: true)
            // Made 0600 beside it, then moved over it: a reader sees the one
            // or the other, whole.
            guard files.createFile(atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600]),
                  rename(staged.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            try? files.removeItem(at: staged)
            log("container: the MCP pass-through's servers couldn't be put in \(file.path): \(error)")
            return
        }
        log("container: its Claude's MCP servers from agent-proxy's pass-through: "
            + (servers.isEmpty && direct.isEmpty ? "none" : (Array(servers.keys) + Array(direct.keys)).sorted().joined(separator: ", ")))
    }

    /// `config` (Claude's `.claude.json`, as read) with Visor's entries in
    /// its `mcpServers` as `servers` say: each set, by its name, and one of
    /// Visor's no longer served taken out. Nil when that changes nothing.
    static func merged(_ config: [String: Any], servers: [String: String], direct: [String: String] = [:], strict: Bool = false) -> [String: Any]? {
        let before = config["mcpServers"] as? [String: Any] ?? [:]
        var after = before
        for (name, entry) in before where (strict || isVisors(entry)) && servers[name] == nil && direct[name] == nil {
            after[name] = nil
        }
        for (name, url) in servers {
            after[name] = serverEntry(url)
        }
        for (name, url) in direct {
            after[name] = directEntry(name, url)
        }
        guard !same(before, after) else { return nil }
        var config = config
        config["mcpServers"] = after
        return config
    }

    /// The entry for a server at `url`: no header of its own, only the
    /// helper that asks for them.
    static func serverEntry(_ url: String) -> [String: Any] {
        ["type": "http", "url": url, "headersHelper": headersHelper]
    }

    /// The entry for an MCP entry at `url`: no credential, Visor's mark alone.
    static func directEntry(_ name: String, _ url: String) -> [String: Any] {
        ["type": "http", "url": url, "headers": [entryMark: name]]
    }

    /// Whether `entry` is one of Visor's: its headersHelper is Visor's, or it
    /// carries Visor's mark.
    static func isVisors(_ entry: Any) -> Bool {
        guard let entry = entry as? [String: Any] else { return false }
        return entry["headersHelper"] as? String == headersHelper || (entry["headers"] as? [String: Any])?[entryMark] != nil
    }

    /// Whether two of `mcpServers` say the same, as JSON.
    private static func same(_ one: [String: Any], _ other: [String: Any]) -> Bool {
        let encode = { (value: [String: Any]) in try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }
        return encode(one) == encode(other)
    }
}

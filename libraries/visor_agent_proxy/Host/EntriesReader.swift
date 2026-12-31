// agent-proxy's entries as the relay reads them (docs/agent-proxy-host-rules.md):
// from settings.json at each request it proxies, read again only when the
// file has changed since (its modification date and size), so an entry edited
// through the settings API applies to the next request, with no restart; and
// each entry's token from the server's secrets, read again within a minute
// (KeptSecret). Until the file has been read, the entries the proxy was
// started with.

import Foundation
import Synchronization
import VisorAgentProxy
import VisorServer

public final class EntriesReader: Sendable {
    private struct Read {
        var stamp: String?
        var entries: [AgentProxySettings.Entry]
    }

    let file: URL
    let secrets: any SecretStore
    let log: @Sendable (String) -> Void
    private let read: Mutex<Read>
    private let tokens = Mutex<[String: KeptSecret]>([:])
    /// The tokens said missing, so each is said once until it's set.
    private let missing = Mutex<Set<String>>([])

    public init(file: URL, initial: [AgentProxySettings.Entry], secrets: any SecretStore, log: @escaping @Sendable (String) -> Void) {
        self.file = file
        self.secrets = secrets
        self.log = log
        read = Mutex(Read(stamp: nil, entries: initial.filter { $0.problem == nil }))
    }

    /// The entries now: the file's, read again when it has changed; the last
    /// read while it can't be read.
    public var current: [AgentProxySettings.Entry] {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let stamp = attributes.map { "\(($0[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)/\(($0[.size] as? NSNumber)?.intValue ?? 0)" }
        if let held = read.withLock({ $0.stamp == stamp && stamp != nil ? $0.entries : nil }) { return held }
        guard let stamp else { return read.withLock { $0.entries } }
        guard let settings = try? AgentProxyHost.configured(at: file) else { return read.withLock { $0.entries } }
        // Whatever wrote them (the settings API, the file by hand): one that can't be an entry is passed over, and said.
        let entries = settings.entries.filter { entry in
            guard let problem = entry.problem else { return true }
            log("entry \(entry.name) passed over: \(problem)")
            return false
        }
        read.withLock { $0 = Read(stamp: stamp, entries: entries) }
        return entries
    }

    /// The headers an entry puts on a request to `host`:`port` from
    /// `caller`, nil when no entry with auth is for it. One entry wins: for
    /// the admin container, one for it alone over one it shares with the
    /// Sessions container. An https entry's are put on inside agent-proxy's
    /// own TLS (`tls`, EntryTunnel); none of another container's. A session
    /// header is never filled here, where the calling agent can't be told
    /// for sure (the guest's own is taken off): the MCP pass-through fills it,
    /// from the agent's own token.
    public func headers(host: String, port: Int, caller: EgressProxy.Caller) -> EntryHeaders? {
        let settings = AgentProxySettings(entries: current)
        let matched = settings.entries(host: host, port: port, lease: caller.lease)
        guard let entry = matched.min(by: { $0.containers.count < $1.containers.count }), let auth = entry.auth,
              let destination = entry.destination else { return nil }
        var set: [(name: String, value: String)] = entry.headers.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        var removed = Set(entry.headers.keys.map { $0.lowercased() })
        removed.insert(auth.header.lowercased())
        if let session = auth.sessionHeader { removed.insert(session.lowercased()) }
        var closed: String?
        if let value = token(auth.token), !value.isEmpty {
            set.append((auth.header, auth.value(value)))
        } else {
            // A read-only one is its token's to limit: without it, nothing goes there.
            if entry.readOnly { closed = "The entry \(entry.name) has no token kept: nothing was sent." }
            if missing.withLock({ $0.insert(auth.token).inserted }) {
                log("entry \(entry.name): no token kept as \(auth.token) (agent-proxy secret-set \(auth.token)): its requests "
                    + (entry.readOnly ? "are refused" : "go on without it"))
            }
        }
        return EntryHeaders(set: set, removed: removed, tls: destination.tls,
                            reads: entry.readOnly ? EntryReads(paths: entry.readablePaths, query: entry.query, closed: closed) : nil,
                            here: entry.onThisComputer.map { EgressProxy.Destination(host: $0.host, port: UInt16(clamping: $0.port)) })
    }

    /// Whether an entry the relay serves (not an MCP one), with auth or
    /// without, is for `host`:`port` and `caller`'s container: its host let
    /// through, as an `egressAllow` destination is.
    public func lists(host: String, port: Int, caller: EgressProxy.Caller) -> Bool {
        AgentProxySettings(entries: current).lists(host: host, port: port, lease: caller.lease)
    }

    /// The MCP entries for `caller` as the pass-through's endpoints: those
    /// for the Sessions container to a native session or the Sessions
    /// container's agents, those for this computer's own sessions to a
    /// native session alone, those for the admin container to its agents;
    /// each with its plain headers and its token's header, and its session
    /// header as `$SESSION_ID`, which the pass-through fills from the caller's
    /// own token. Those named in `excluding` (an upstream still of that name)
    /// left out.
    public func mcpEndpoints(for caller: NativeMCPProxy.Caller, excluding: Set<String>) -> [NativeMCPProxy.Endpoint] {
        mcpEntries(for: caller).filter { !excluding.contains($0.name) }.map { entry in
            var headers = entry.headers
            if let auth = entry.auth {
                if let value = token(auth.token), !value.isEmpty { headers[auth.header] = auth.value(value) }
                if let session = auth.sessionHeader { headers[session] = "$SESSION_ID" }
            }
            return NativeMCPProxy.Endpoint(name: entry.name, url: entry.url, headers: headers, withheldTools: entry.withheldTools,
                                           containerHost: entry.containerHost, sessions: entry.sessions,
                                           elsewhereOnly: entry.elsewhereOnly, adminAlone: entry.isForAdminAlone)
        }
    }

    /// The MCP entries' names for `caller`: servers its agents may reach through the pass-through.
    public func mcpNames(for caller: NativeMCPProxy.Caller) -> Set<String> { Set(mcpEntries(for: caller).map(\.name)) }

    private func mcpEntries(for caller: NativeMCPProxy.Caller) -> [AgentProxySettings.Entry] {
        let lease = caller == .admin ? AgentProxySettings.adminLease : AgentProxySettings.sessionsLease
        return current.filter { $0.mcp && ($0.applies(toLease: lease) || caller == .native && $0.isForThisComputer) }
    }

    /// A token's value now, read again within a minute.
    private func token(_ name: String) -> String? {
        let kept = tokens.withLock { held in
            if let kept = held[name] { return kept }
            let made = KeptSecret(name, in: secrets)
            held[name] = made
            return made
        }
        // A value with a line break would end the header it's put in: never used.
        guard let value = kept.value, !value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) else { return nil }
        missing.withLock { _ = $0.remove(name) }
        return value
    }
}

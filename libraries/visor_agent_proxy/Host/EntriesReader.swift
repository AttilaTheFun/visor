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
        read = Mutex(Read(stamp: nil, entries: initial))
    }

    /// The entries now: the file's, read again when it has changed; the last
    /// read while it can't be read.
    public var current: [AgentProxySettings.Entry] {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let stamp = attributes.map { "\(($0[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)/\(($0[.size] as? NSNumber)?.intValue ?? 0)" }
        if let held = read.withLock({ $0.stamp == stamp && stamp != nil ? $0.entries : nil }) { return held }
        guard let stamp else { return read.withLock { $0.entries } }
        guard let settings = try? AgentProxyHost.configured(at: file) else { return read.withLock { $0.entries } }
        let entries = settings?.entries ?? []
        read.withLock { $0 = Read(stamp: stamp, entries: entries) }
        return entries
    }

    /// The headers the entries put on a request to `host`:`port` from
    /// `caller`, nil when no entry with auth is for it. An https entry's are
    /// not put on here (its TLS is the host's own, end to end), nor any of
    /// another container's.
    public func headers(host: String, port: Int, caller: EgressProxy.Caller) -> EntryHeaders? {
        let settings = AgentProxySettings(entries: current)
        let matched = settings.entries(host: host, port: port, lease: caller.lease).filter { $0.destination?.tls == false }
        guard !matched.isEmpty else { return nil }
        var set: [(name: String, value: String)] = []
        var removed: Set<String> = []
        for entry in matched {
            guard let auth = entry.auth else { continue }
            removed.insert(auth.header.lowercased())
            if let value = token(auth.token), !value.isEmpty {
                set.append((auth.header, auth.value(value)))
            } else if missing.withLock({ $0.insert(auth.token).inserted }) {
                log("entry \(entry.name): no token kept as \(auth.token) (agent-proxy secret-set \(auth.token)): its requests go on without it")
            }
            if let session = auth.sessionHeader {
                removed.insert(session.lowercased())
                set.append((session, caller.agent ?? caller.lease))
            }
        }
        return EntryHeaders(set: set, removed: removed)
    }

    /// The MCP entries for the Sessions container as the pass-through's
    /// endpoints, each with its token's header (and its session header as
    /// `$SESSION_ID`, which the pass-through fills); an https one's url as it
    /// is (the pass-through reaches http alone, and says so). Those named in
    /// `excluding` (an upstream still of that name) left out.
    public func mcpEndpoints(excluding: Set<String>) -> [NativeMCPProxy.Endpoint] {
        current.filter { $0.mcp && $0.applies(toLease: AgentProxySettings.sessionsLease) && !excluding.contains($0.name) }.map { entry in
            var headers: [String: String] = [:]
            if let auth = entry.auth {
                if let value = token(auth.token), !value.isEmpty { headers[auth.header] = auth.value(value) }
                if let session = auth.sessionHeader { headers[session] = "$SESSION_ID" }
            }
            return NativeMCPProxy.Endpoint(name: entry.name, url: entry.url, headers: headers)
        }
    }

    /// A token's value now, read again within a minute.
    private func token(_ name: String) -> String? {
        let kept = tokens.withLock { held in
            if let kept = held[name] { return kept }
            let made = KeptSecret(name, in: secrets)
            held[name] = made
            return made
        }
        let value = kept.value
        if value != nil { missing.withLock { _ = $0.remove(name) } }
        return value
    }
}

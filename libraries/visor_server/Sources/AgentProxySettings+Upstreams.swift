// agent-proxy's MCP upstreams as live configuration: where each forwards to,
// with what headers and which secret ones, changed through the settings API
// (VisorServer+AgentProxyUpstreams) and taken by the running pass-through at
// once, as a forward proxy's routes are (AgentProxyHost.Running's
// `updateUpstreams`), never with a restart. A call in flight finishes on the
// upstream it started with.

import Foundation

extension AgentProxySettings.Upstream {
    /// Why it can't be an upstream, for a person; nil when it can.
    public var problem: String? {
        if let why = Self.nameProblem(name) { return why }
        // The pass-through forwards plain HTTP (NativeMCPProxy.answerMCP); TLS is the upstream's own front's.
        guard let parts = URLComponents(string: url), parts.scheme == "http", let host = parts.host, !host.isEmpty else {
            return "\(name)'s url must be an http:// address with a host, not \(url.isEmpty ? "nothing" : url)."
        }
        for (header, value) in headers {
            if !Self.isHeaderName(header) { return "\(name)'s header \(header) isn't a header's name (letters, digits, - and _)." }
            if value.contains(where: { $0 == "\r" || $0 == "\n" }) { return "\(name)'s header \(header) has a line break in its value." }
        }
        for header in secretHeaders where !Self.isHeaderName(header) {
            return "\(name)'s secret header \(header) isn't a header's name (letters, digits, - and _)."
        }
        if let tool = withheldTools.first(where: { $0.isEmpty || $0.contains(where: \.isWhitespace) }) {
            return "\(name)'s withheld tool \"\(tool)\" isn't a tool's name."
        }
        if let host = containerHost, host.isEmpty || host.contains(where: { $0.isWhitespace || $0 == "/" }) {
            return "\(name)'s containerHost must be a host, with a port if it has one (nimbus.agent.internal:7480), not \(host)."
        }
        return nil
    }

    /// Why `name` can't name an upstream (`/mcp/<name>`), or nil.
    public static func nameProblem(_ name: String) -> String? {
        let allowed = name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-" || $0 == "_") }
        guard !name.isEmpty, name.count <= 63, allowed, name.first?.isLetter == true else {
            return "An upstream's name is lower-case letters, digits, - and _, starting with a letter: not \(name.isEmpty ? "nothing" : name)."
        }
        if name == "gh" { return "gh is retired (gh_mcp): GitHub goes through the relay." }
        return nil
    }

    /// Whether `name` is a header's name the secrets can be kept under
    /// (`mcp/<upstream>/<header>`).
    static func isHeaderName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

/// A change to one upstream (`PUT /api/agent-proxy/upstreams/<name>`): each
/// field given replaces the upstream's; one left out keeps it. A new upstream
/// takes the given fields, its url required. `containerHost: null` clears it.
public struct UpstreamChange: Equatable, Sendable {
    public var url: String?
    public var headers: [String: String]?
    public var secretHeaders: [String]?
    public var withheldTools: [String]?
    /// Absent: kept. `.some(nil)`: cleared.
    public var containerHost: String??

    public init(url: String? = nil, headers: [String: String]? = nil, secretHeaders: [String]? = nil, withheldTools: [String]? = nil,
                containerHost: String?? = nil) {
        self.url = url
        self.headers = headers
        self.secretHeaders = secretHeaders
        self.withheldTools = withheldTools
        self.containerHost = containerHost
    }

    /// The change a JSON object says, or why it can't be read.
    public static func read(_ data: Data) -> Result<UpstreamChange, UpstreamChangeError> {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(UpstreamChangeError("Send a JSON object of the fields to set: url, headers, secretHeaders, withheldTools, containerHost."))
        }
        let known: Set<String> = ["url", "headers", "secretHeaders", "withheldTools", "containerHost", "name"]
        if let unknown = object.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(UpstreamChangeError("\(unknown) isn't an upstream's field."))
        }
        var change = UpstreamChange()
        if let value = object["url"] {
            guard let url = value as? String else { return .failure(UpstreamChangeError("url is a string.")) }
            change.url = url
        }
        if let value = object["headers"] {
            guard let headers = value as? [String: String] else { return .failure(UpstreamChangeError("headers is an object of strings.")) }
            change.headers = headers
        }
        if let value = object["secretHeaders"] {
            guard let names = value as? [String] else { return .failure(UpstreamChangeError("secretHeaders is a list of header names.")) }
            change.secretHeaders = names
        }
        if let value = object["withheldTools"] {
            guard let tools = value as? [String] else { return .failure(UpstreamChangeError("withheldTools is a list of tool names.")) }
            change.withheldTools = tools
        }
        if let value = object["containerHost"] {
            if value is NSNull {
                change.containerHost = .some(nil)
            } else if let host = value as? String {
                change.containerHost = .some(host)
            } else {
                return .failure(UpstreamChangeError("containerHost is a string, or null to clear it."))
            }
        }
        return .success(change)
    }

    /// The JSON body that says this change (the command line's, `agent-proxy upstream-set`).
    public var json: Data {
        var object: [String: Any] = [:]
        if let url { object["url"] = url }
        if let headers { object["headers"] = headers }
        if let secretHeaders { object["secretHeaders"] = secretHeaders }
        if let withheldTools { object["withheldTools"] = withheldTools }
        if let containerHost { object["containerHost"] = containerHost.map { $0 as Any } ?? NSNull() }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    /// `upstream` changed; a new one (nil) when its url is given.
    public func applied(to upstream: AgentProxySettings.Upstream?, name: String) -> Result<AgentProxySettings.Upstream, UpstreamChangeError> {
        guard var changed = upstream ?? url.map({ AgentProxySettings.Upstream(name: name, url: $0) }) else {
            return .failure(UpstreamChangeError("There's no upstream \(name) yet: give its url to make one."))
        }
        if let url { changed.url = url }
        if let headers { changed.headers = headers }
        if let secretHeaders { changed.secretHeaders = secretHeaders }
        if let withheldTools { changed.withheldTools = withheldTools }
        if let containerHost { changed.containerHost = containerHost }
        if let problem = changed.problem { return .failure(UpstreamChangeError(problem)) }
        return .success(changed)
    }
}

public struct UpstreamChangeError: Error, Equatable, Sendable {
    public let why: String
    public init(_ why: String) { self.why = why }
}

extension AgentProxySettings {
    /// These settings with `upstream` in place of the one of its name (or
    /// added), the pass-through made where there's none (its usual port).
    public func setting(_ upstream: Upstream) -> AgentProxySettings {
        var settings = self
        var mcp = settings.mcp ?? MCP()
        if let index = mcp.upstreams.firstIndex(where: { $0.name == upstream.name }) {
            mcp.upstreams[index] = upstream
        } else {
            mcp.upstreams.append(upstream)
        }
        settings.mcp = mcp
        return settings
    }

    /// These settings without the upstream `name`; nil when there's none.
    public func removing(upstream name: String) -> AgentProxySettings? {
        guard var mcp = mcp, mcp.upstreams.contains(where: { $0.name == name }) else { return nil }
        mcp.upstreams.removeAll { $0.name == name }
        var settings = self
        settings.mcp = mcp
        return settings
    }
}

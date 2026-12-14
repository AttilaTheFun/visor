// agent-proxy's MCP upstreams through the settings API, as live
// configuration (AgentProxySettings+Upstreams):
//
//   GET    /api/agent-proxy/upstreams         {upstreams: [...]}, each with
//                                             `secretsKept`: its secret headers
//                                             whose values are kept (never a value)
//   GET    /api/agent-proxy/upstreams/<name>  that one
//   PUT    /api/agent-proxy/upstreams/<name>  UpstreamChange: the fields given
//                                             set, a new one made with its url;
//                                             the upstream as it is now
//   DELETE /api/agent-proxy/upstreams/<name>  taken out
//
// Admin routes, as every REST route is. A change is kept in settings.json
// and told to the host (`agentProxyChanged`), which gives it to the running
// pass-through at once (MacAgentProxy.refold, the Linux server's own): no
// restart, and a call in flight finishes on the upstream it started with.
// Secret headers' values stay `agent-proxy secret-set`'s: never here.

import Foundation
import VisorProtocol

extension VisorServer {
    func restAgentProxyUpstreams(_ call: RESTCall) -> HTTPResponse {
        let name = call.parts.count == 3 ? call.parts[2] : nil
        switch (call.request.method, name) {
        case ("GET", nil):
            let upstreams = settings.agentProxy?.mcp?.upstreams ?? []
            return .json(Self.upstreamsJSON(upstreams.map(upstreamJSON)))
        case ("GET", let name?):
            guard let upstream = settings.agentProxy?.mcp?.upstreams.first(where: { $0.name == name }) else {
                return HTTPResponse(404, Envelope.error("There's no upstream \(name).").encoded())
            }
            return .json(Self.encoded(upstreamJSON(upstream)))
        case ("PUT", let name?):
            if let why = AgentProxySettings.Upstream.nameProblem(name) { return HTTPResponse(400, Envelope.error(why).encoded()) }
            let change: UpstreamChange
            switch UpstreamChange.read(Data(call.request.body.utf8)) {
            case .success(let read): change = read
            case .failure(let error): return HTTPResponse(400, Envelope.error(error.why).encoded())
            }
            let current = settings.agentProxy?.mcp?.upstreams.first(where: { $0.name == name })
            switch change.applied(to: current, name: name) {
            case .failure(let error):
                return HTTPResponse(400, Envelope.error(error.why).encoded())
            case .success(let upstream):
                settings.agentProxy = (settings.agentProxy ?? AgentProxySettings()).setting(upstream)
                Self.log("agent-proxy: upstream \(name) \(current == nil ? "added" : "changed"): \(upstream.url)")
                return .json(Self.encoded(upstreamJSON(upstream)))
            }
        case ("DELETE", let name?):
            guard let without = settings.agentProxy?.removing(upstream: name) else {
                return HTTPResponse(404, Envelope.error("There's no upstream \(name).").encoded())
            }
            settings.agentProxy = without
            Self.log("agent-proxy: upstream \(name) taken out")
            return .json(Self.upstreamsJSON((without.mcp?.upstreams ?? []).map(upstreamJSON)))
        default:
            return HTTPResponse(404, "{\"error\":\"not found\"}")
        }
    }

    /// An upstream as the API says it: its settings, and which of its secret
    /// headers have a value kept (never the value).
    func upstreamJSON(_ upstream: AgentProxySettings.Upstream) -> [String: Any] {
        var object: [String: Any] = ["name": upstream.name, "url": upstream.url, "headers": upstream.headers,
                                     "secretHeaders": upstream.secretHeaders, "withheldTools": upstream.withheldTools]
        object["containerHost"] = upstream.containerHost.map { $0 as Any } ?? NSNull()
        object["secretsKept"] = upstream.secretHeaders.filter { header in
            let key = AgentProxySettings.secretKey(AgentProxySettings.mcpSecretName(upstream: upstream.name, header: header))
            return !(Self.secrets.get(key) ?? "").isEmpty
        }
        return object
    }

    static func upstreamsJSON(_ upstreams: [[String: Any]]) -> String { encoded(["upstreams": upstreams]) }

    static func encoded(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

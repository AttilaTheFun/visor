// Whether an MCP entry's server answers now, for Settings' Check
// (`POST /api/agent-proxy/entries/<name>/check`, an admin's): it's greeted
// and asked for its tools with the entry's headers and token, as the
// pass-through would, straight from here.
//
//   {"answers": true, "tools": 12}
//   {"answers": false, "problem": "It refused the token."}

import Foundation
import VisorProtocol

extension VisorServer {
    func restCheckEntry(_ name: String) async -> HTTPResponse {
        guard let entry = settings.agentProxy?.entries.first(where: { $0.name == name }) else {
            return HTTPResponse(404, Envelope.error("There's no entry \(name).").encoded())
        }
        guard entry.mcp else { return HTTPResponse(400, Envelope.error("\(name) isn't an MCP server.").encoded()) }
        switch await Self.checked(entry) {
        case .success(let tools): return .json(Self.encodedObject(["answers": true, "tools": tools]))
        case .failure(let why): return .json(Self.encodedObject(["answers": false, "problem": why.message]))
        }
    }

    /// How many tools `entry`'s server gives agents (its withheld ones not
    /// counted), or why it can't be used, for a person.
    static func checked(_ entry: AgentProxySettings.Entry) async -> Result<Int, EntryRefusal> {
        var headers = entry.headers
        if let auth = entry.auth {
            switch secrets.lookup(AgentProxySettings.secretKey(auth.token)) {
            case .found(let token) where !token.isEmpty: headers[auth.header] = auth.value(token.trimmingCharacters(in: .whitespacesAndNewlines))
            case .unreadable: return .failure(EntryRefusal(message: "Its token can't be read from this computer's keychain now."))
            default: return .failure(EntryRefusal(message: "No token is kept for it."))
            }
        }
        // A marked one as its calls go: never to this computer itself.
        let connection = MCPConnection(url: entry.url, headers: headers, fetch: entry.elsewhereOnly ? ServerPlatform.current.host.fetchElsewhere : nil)
        do {
            var names: [String] = []
            var cursor: String?
            for _ in 0..<MCPProxy.pages {
                let page = try await connection.request("tools/list", .object(cursor.map { ["cursor": .string($0)] } ?? [:]), timeout: checkTimeout)
                names += (page["tools"].array ?? []).compactMap { $0["name"].string }
                cursor = page["nextCursor"].string
                if cursor == nil { break }
            }
            return .success(names.filter { !entry.withheldTools.contains($0) }.count)
        } catch MCPProxyError.http(let status, _) where status == 401 || status == 403 {
            return .failure(EntryRefusal(message: entry.auth == nil ? "It asks for a token." : "It refused the token."))
        } catch MCPProxyError.unreachable(let why) where entry.elsewhereOnly {
            return .failure(EntryRefusal(message: "It can't be reached: \(why)."))
        } catch MCPProxyError.unreachable {
            return .failure(EntryRefusal(message: "It doesn't answer. Is it running?"))
        } catch {
            return .failure(EntryRefusal(message: "\(error)"))
        }
    }

    /// How long a check waits for each answer, in seconds.
    static let checkTimeout: Double = 10
}

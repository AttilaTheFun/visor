// agent-proxy's MCP upstreams from the command line, asked of the server
// running on this computer (its settings API: VisorServer+AgentProxyUpstreams),
// so a change is live in the running proxy, with no restart:
//
//   agent-proxy upstreams                       each upstream, one per line
//   agent-proxy upstream-set <name> [options]   one set: the options given
//                                               change it; a new one needs --url
//   agent-proxy upstream-remove <name>          one taken out
//
// upstream-set's options (each `--name=value` or `--name value`):
//   --url=<http://host:port/path>
//   --header=<Name>=<value>     repeated; replaces the plain headers
//   --no-headers                clears them
//   --secret-header=<Name>      repeated; replaces the secret headers' names
//                               (their values: `agent-proxy secret-set
//                               mcp/<name>/<header>`, never here)
//   --no-secret-headers
//   --withheld-tool=<tool>      repeated; replaces the withheld tools
//   --no-withheld-tools
//   --container-host=<host:port>, --no-container-host
//
// Nothing secret is printed: an upstream's secret headers by name alone,
// each with whether its value is kept. The host gives `call`: Visor.app's
// executable over the server's socket file with the admin token from the
// keychain (MacAgentProxy), visor-server over its trusted socket
// (ServerCommand).

import Foundation
import VisorProtocol

public enum UpstreamCommand {
    /// One REST call to the running server: its status and body.
    public typealias Call = @MainActor (_ method: String, _ path: String, _ body: String) async throws -> (status: Int, body: String)

    public static let verbs: Set<String> = ["upstreams", "upstream-set", "upstream-remove"]

    public static let usage = """
        Usage: agent-proxy upstreams
               agent-proxy upstream-set <name> [--url=URL] [--header=NAME=VALUE]... [--no-headers]
                   [--secret-header=NAME]... [--no-secret-headers] [--withheld-tool=TOOL]... [--no-withheld-tools]
                   [--container-host=HOST:PORT] [--no-container-host]
               agent-proxy upstream-remove <name>
        """

    /// Runs `arguments` (from the verb on); the process's exit status.
    @MainActor
    public static func main(_ arguments: [String], call: Call,
                            out: (String) -> Void = { print($0) }, err: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) })
        async -> Int32 {
        let request: (method: String, path: String, body: String)
        switch parse(arguments) {
        case .failure(let error):
            err("agent-proxy: \(error.why)\n\n\(usage)")
            return 2
        case .success(let made):
            request = made
        }
        let answer: (status: Int, body: String)
        do {
            answer = try await call(request.method, request.path, request.body)
        } catch let error as UpstreamChangeError {
            err("agent-proxy: \(error.why)")
            return 1
        } catch {
            err("agent-proxy: \(error)")
            return 1
        }
        guard answer.status == 200 else {
            let said = parseJSON(answer.body)?["error"].string ?? parseJSON(answer.body)?["message"].string ?? answer.body
            err("agent-proxy: \(said.isEmpty ? "the server answered \(answer.status)" : said)")
            return 1
        }
        let object = (try? JSONSerialization.jsonObject(with: Data(answer.body.utf8))) as? [String: Any] ?? [:]
        if let list = object["upstreams"] as? [[String: Any]] {
            if list.isEmpty { out("No upstreams.") }
            for upstream in list { out(describe(upstream)) }
        } else {
            out(describe(object))
        }
        return 0
    }

    /// The REST call `arguments` ask for, or why they can't be read.
    public static func parse(_ arguments: [String]) -> Result<(method: String, path: String, body: String), UpstreamChangeError> {
        guard let verb = arguments.first, verbs.contains(verb) else { return .failure(UpstreamChangeError("upstreams, upstream-set or upstream-remove")) }
        let base = "/api/agent-proxy/upstreams"
        if verb == "upstreams" {
            return arguments.count == 1 ? .success(("GET", base, "")) : .failure(UpstreamChangeError("upstreams takes nothing more"))
        }
        guard arguments.count >= 2, !arguments[1].hasPrefix("-") else { return .failure(UpstreamChangeError("\(verb) takes the upstream's name")) }
        let name = arguments[1]
        if let why = AgentProxySettings.Upstream.nameProblem(name) { return .failure(UpstreamChangeError(why)) }
        let path = base + "/" + name
        if verb == "upstream-remove" {
            return arguments.count == 2 ? .success(("DELETE", path, "")) : .failure(UpstreamChangeError("upstream-remove takes the name alone"))
        }
        var change = UpstreamChange()
        var rest = Array(arguments.dropFirst(2))
        var headers: [String: String]?, secretHeaders: [String]?, withheldTools: [String]?
        while !rest.isEmpty {
            let word = rest.removeFirst()
            let flags: Set<String> = ["--no-headers", "--no-secret-headers", "--no-withheld-tools", "--no-container-host"]
            if flags.contains(word) {
                switch word {
                case "--no-headers": headers = [:]
                case "--no-secret-headers": secretHeaders = []
                case "--no-withheld-tools": withheldTools = []
                default: change.containerHost = .some(nil)
                }
                continue
            }
            let option: String, value: String
            if let equals = word.firstIndex(of: "="), word.hasPrefix("--") {
                option = String(word[..<equals])
                value = String(word[word.index(after: equals)...])
            } else if word.hasPrefix("--"), !rest.isEmpty {
                option = word
                value = rest.removeFirst()
            } else {
                return .failure(UpstreamChangeError("\(word) isn't an option of upstream-set"))
            }
            switch option {
            case "--url": change.url = value
            case "--header":
                guard let equals = value.firstIndex(of: "="), equals != value.startIndex else {
                    return .failure(UpstreamChangeError("--header takes NAME=VALUE, not \(value)"))
                }
                headers = (headers ?? [:]).merging([String(value[..<equals]): String(value[value.index(after: equals)...])]) { _, new in new }
            case "--secret-header": secretHeaders = (secretHeaders ?? []) + [value]
            case "--withheld-tool": withheldTools = (withheldTools ?? []) + [value]
            case "--container-host": change.containerHost = .some(value)
            default: return .failure(UpstreamChangeError("\(option) isn't an option of upstream-set"))
            }
        }
        change.headers = headers
        change.secretHeaders = secretHeaders
        change.withheldTools = withheldTools
        return .success(("PUT", path, String(decoding: change.json, as: UTF8.self)))
    }

    /// An upstream as the API said it, on one line: never a secret's value.
    static func describe(_ upstream: [String: Any]) -> String {
        let name = upstream["name"] as? String ?? "?"
        let url = upstream["url"] as? String ?? "?"
        var parts = ["\(name): \(url)"]
        if let headers = upstream["headers"] as? [String: String], !headers.isEmpty {
            parts.append("headers " + headers.keys.sorted().map { "\($0)=\(headers[$0] ?? "")" }.joined(separator: ", "))
        }
        if let secret = upstream["secretHeaders"] as? [String], !secret.isEmpty {
            let kept = Set(upstream["secretsKept"] as? [String] ?? [])
            parts.append("secret headers " + secret.map { "\($0) (\(kept.contains($0) ? "kept" : "not kept: agent-proxy secret-set mcp/\(name)/\($0.lowercased())"))" }
                .joined(separator: ", "))
        }
        if let tools = upstream["withheldTools"] as? [String], !tools.isEmpty { parts.append("withheld " + tools.joined(separator: ", ")) }
        if let host = upstream["containerHost"] as? String { parts.append("containers at \(host)") }
        return parts.joined(separator: " · ")
    }
}

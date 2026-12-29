// agent-proxy's entries from the command line (docs/agent-proxy-host-rules.md),
// asked of the server running on this computer (VisorServer+AgentProxyEntries),
// so a change is live in its proxy, with no restart:
//
//   agent-proxy entries                       each entry, a line each
//   agent-proxy entry-set <name> [options]    one set: the options given change
//                                             it; a new one needs --url
//   agent-proxy entry-remove <name>           one taken out
//
// entry-set's options (`--name=value` or `--name value`):
//   --url=<http://host:port/path>
//   --header=<Name> --token=<name>    the auth header and the keychain item its
//                                     value is (`agent-proxy secret-set <name>`,
//                                     from standard input: never here); given
//                                     together
//   --prefix=<word>                   before the token (Bearer), with them
//   --session-header=<Name>           the calling agent, with them
//   --no-auth                         no header: the host let through as it is
//   --mcp, --no-mcp                   listed to the agents as an MCP server, or not
//   --containers=sessions,admin,mac   where it applies (a new one: sessions);
//                                     mac: the sessions on this computer itself
//   --container-host=<host:port>      where the guests reach the server's own
//                                     URLs (X-Forwarded-Host on container
//                                     agents' MCP calls); --no-container-host
//   --withheld-tools=<a,b>            tools never listed or called
//   --read-only                       GET and HEAD alone go to its host;
//                                     --no-read-only: any request again
//   --paths=</a,/b>                   the paths a read-only one may read
//                                     under; --query: with a query too
//                                     (--no-query)
//
// Nothing secret is printed: a token by its name, kept or not. The host
// gives `call`: Visor.app's executable over the server's socket file with the
// admin token from the keychain (MacAgentProxy), visor-server over its
// trusted socket (ServerCommand).

import Foundation
import VisorProtocol

public enum EntryCommand {
    /// One REST call to the running server: its status and body.
    public typealias Call = @MainActor (_ method: String, _ path: String, _ body: String) async throws -> (status: Int, body: String)

    public static let verbs: Set<String> = ["entries", "entry-set", "entry-remove"]

    public static let usage = """
        Usage: agent-proxy entries
               agent-proxy entry-set <name> [--url=URL] [--header=NAME --token=SECRET [--prefix=WORD] [--session-header=NAME]]
                   [--no-auth] [--mcp | --no-mcp] [--containers=sessions,admin,mac]
                   [--container-host=HOST:PORT | --no-container-host] [--withheld-tools=A,B]
                   [--read-only [--paths=/A,/B] [--query] | --no-read-only]
               agent-proxy entry-remove <name>
        """

    /// What went wrong, for a person.
    public struct Refusal: Error, Equatable, Sendable {
        public let why: String
        public init(_ why: String) { self.why = why }
    }

    /// Runs `arguments` (from the verb on); the process's exit status.
    @MainActor
    public static func main(_ arguments: [String], call: Call,
                            out: (String) -> Void = { print($0) }, err: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) })
        async -> Int32 {
        let request: (method: String, path: String, body: String)
        switch parse(arguments) {
        case .failure(let refusal):
            err("agent-proxy: \(refusal.why)\n\n\(usage)")
            return 2
        case .success(let made):
            request = made
        }
        let answer: (status: Int, body: String)
        do {
            answer = try await call(request.method, request.path, request.body)
        } catch let refusal as Refusal {
            err("agent-proxy: \(refusal.why)")
            return 1
        } catch {
            err("agent-proxy: \(error)")
            return 1
        }
        guard answer.status == 200 else {
            let said = parseJSON(answer.body)?["message"].string ?? parseJSON(answer.body)?["error"].string ?? answer.body
            err("agent-proxy: \(said.isEmpty ? "the server answered \(answer.status)" : said)")
            return 1
        }
        let object = (try? JSONSerialization.jsonObject(with: Data(answer.body.utf8))) as? [String: Any] ?? [:]
        if let list = object["entries"] as? [[String: Any]] {
            if list.isEmpty { out("No entries.") }
            for entry in list { out(describe(entry)) }
        } else {
            out(describe(object))
        }
        return 0
    }

    /// The REST call `arguments` ask for, or why they can't be read.
    public static func parse(_ arguments: [String]) -> Result<(method: String, path: String, body: String), Refusal> {
        guard let verb = arguments.first, verbs.contains(verb) else { return .failure(Refusal("entries, entry-set or entry-remove")) }
        let base = "/api/agent-proxy/entries"
        if verb == "entries" { return arguments.count == 1 ? .success(("GET", base, "")) : .failure(Refusal("entries takes nothing more")) }
        guard arguments.count >= 2, !arguments[1].hasPrefix("-") else { return .failure(Refusal("\(verb) takes the entry's name")) }
        let name = arguments[1]
        if let why = AgentProxySettings.Entry.nameProblem(name) { return .failure(Refusal(why)) }
        let path = base + "/" + name
        if verb == "entry-remove" {
            return arguments.count == 2 ? .success(("DELETE", path, "")) : .failure(Refusal("entry-remove takes the name alone"))
        }
        var object: [String: Any] = [:]
        var auth: [String: String] = [:]
        var noAuth = false
        var rest = Array(arguments.dropFirst(2))
        while !rest.isEmpty {
            let word = rest.removeFirst()
            switch word {
            case "--no-auth": noAuth = true; continue
            case "--mcp": object["mcp"] = true; continue
            case "--no-mcp": object["mcp"] = false; continue
            case "--read-only": object["readOnly"] = true; continue
            case "--no-read-only":
                object["readOnly"] = false
                object["paths"] = [String]()
                object["query"] = false
                continue
            case "--query": object["query"] = true; continue
            case "--no-query": object["query"] = false; continue
            case "--no-container-host": object["containerHost"] = NSNull(); continue
            default: break
            }
            let option: String, value: String
            if let equals = word.firstIndex(of: "="), word.hasPrefix("--") {
                option = String(word[..<equals])
                value = String(word[word.index(after: equals)...])
            } else if word.hasPrefix("--"), !rest.isEmpty {
                option = word
                value = rest.removeFirst()
            } else {
                return .failure(Refusal("\(word) isn't an option of entry-set"))
            }
            switch option {
            case "--url": object["url"] = value
            case "--header": auth["header"] = value
            case "--token": auth["token"] = value
            case "--prefix": auth["prefix"] = value
            case "--session-header": auth["sessionHeader"] = value
            case "--containers": object["containers"] = value.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            case "--paths": object["paths"] = value.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            case "--container-host": object["containerHost"] = value
            case "--withheld-tools": object["withheldTools"] = value.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            default: return .failure(Refusal("\(option) isn't an option of entry-set"))
            }
        }
        if noAuth, !auth.isEmpty { return .failure(Refusal("--no-auth takes no --header or --token")) }
        if noAuth { object["auth"] = NSNull() }
        if !auth.isEmpty {
            guard auth["header"] != nil, auth["token"] != nil else { return .failure(Refusal("--header and --token go together")) }
            object["auth"] = auth
        }
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return .success(("PUT", path, body))
    }

    /// An entry as the API said it, on one line: never a token's value.
    static func describe(_ entry: [String: Any]) -> String {
        let name = entry["name"] as? String ?? "?"
        var parts = ["\(name): \(entry["url"] as? String ?? "?")"]
        if let auth = entry["auth"] as? [String: Any], let header = auth["header"] as? String, let token = auth["token"] as? String {
            let kept = entry["tokenKept"] as? Bool ?? false
            let prefix = (auth["prefix"] as? String).map { "\($0) " } ?? ""
            parts.append("\(header): \(prefix)<\(token): \(kept ? "kept" : "not kept: agent-proxy secret-set \(token)")>")
            if let session = auth["sessionHeader"] as? String { parts.append("\(session): the calling agent") }
        } else {
            parts.append("no auth")
        }
        if entry["readOnly"] as? Bool == true { parts.append("reads alone" + (entry["query"] as? Bool == true ? ", with a query" : "")) }
        if let paths = entry["paths"] as? [String], !paths.isEmpty { parts.append("under " + paths.joined(separator: ", ")) }
        if let guest = entry["guestURL"] as? String { parts.append("on this computer itself, containers reach it at \(guest)") }
        if entry["mcp"] as? Bool == true { parts.append("MCP") }
        if let containers = entry["containers"] as? [String] { parts.append("for " + containers.joined(separator: ", ")) }
        if let host = entry["containerHost"] as? String { parts.append("guests reach its URLs at \(host)") }
        if let tools = entry["withheldTools"] as? [String], !tools.isEmpty { parts.append("withholds " + tools.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

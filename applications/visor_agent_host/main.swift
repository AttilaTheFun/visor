import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VisorMCPBridge

// visor-agent-host, in the Sessions container (the program's name is from
// when it was each agent's host):
// - `mcp-headers`: the headers a container agent's Claude shows
//   agent-proxy's MCP pass-through (its headersHelper);
// - `codex-refresh`: the container's Codex sign-in refreshed ahead of its
//   expiry, under Codex's lock (CodexRefresh), one JSON line said.
let command = CommandLine.arguments.dropFirst().first
if command == "mcp-headers" {
    exit(MCPHeadersMain.run(ProcessInfo.processInfo.environment))
}
if command == "codex-refresh" {
    let environment = ProcessInfo.processInfo.environment
    guard let home = environment["CODEX_HOME"], !home.isEmpty else {
        print(CodexRefresh.Outcome(.failed, message: "CODEX_HOME isn't set").json.encoded())
        exit(1)
    }
    let outcome = CodexRefresh.run(home: home, environment: environment) { request in
        guard let url = URL(string: request.url) else { return nil }
        var asked = URLRequest(url: url, timeoutInterval: 45)
        asked.httpMethod = "POST"
        asked.setValue("application/json", forHTTPHeaderField: "Content-Type")
        asked.httpBody = request.body
        let answered = Answered()
        let done = DispatchSemaphore(value: 0)
        URLSession(configuration: .ephemeral).dataTask(with: asked) { data, response, _ in
            if let status = (response as? HTTPURLResponse)?.statusCode { answered.set((status, data ?? Data())) }
            done.signal()
        }.resume()
        done.wait()
        return answered.value
    }
    print(outcome.json.encoded())
    exit(outcome.kind == .failed ? 1 : 0)
}
if command == "--version" {
    print("visor-agent-host")
    exit(0)
}
FileHandle.standardError.write(Data("usage: visor-agent-host mcp-headers | codex-refresh\n".utf8))
exit(64)

/// The answer, handed from URLSession's queue.
final class Answered: @unchecked Sendable {
    private let lock = NSLock()
    private var held: (status: Int, body: Data)?
    var value: (status: Int, body: Data)? { lock.withLock { held } }
    func set(_ answer: (status: Int, body: Data)) { lock.withLock { held = answer } }
}

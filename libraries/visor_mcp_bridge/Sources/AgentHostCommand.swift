import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization

/// visor-agent-host's commands (the program's name is from when it was each
/// agent's host), the same whichever program is run by that name: the one in
/// Visor's bundle, or visor-server in the containers, where it's a link to
/// it (tools/linux_programs.sh). A command known to one alone was never
/// there in the container.
/// - `mcp-headers`: the headers a container agent's Claude shows
///   agent-proxy's MCP pass-through (its headersHelper);
/// - `codex-refresh`: the container's Codex sign-in refreshed ahead of its
///   expiry, under Codex's lock (CodexRefresh), one JSON line said;
/// - `bazel-setup`: Bazel's Java given the container's trust, and the
///   computer's own lines for it, as the container boots (BazelSetup).
public enum AgentHostCommand {
    public static let name = "visor-agent-host"

    /// Runs what `arguments` (without the program's own name) ask for: its
    /// exit status, 64 for what is no command.
    public static func run(_ arguments: [String], environment: [String: String]) -> Int32 {
        switch arguments.first {
        case "mcp-headers":
            return MCPHeadersMain.run(environment)
        case "codex-refresh":
            return refreshCodex(environment)
        case "bazel-setup":
            guard let problem = BazelSetup.run(lines: arguments.dropFirst().first ?? "", needed: arguments.dropFirst(2).first ?? "") else { return 0 }
            FileHandle.standardError.write(Data((problem + "\n").utf8))
            return 1
        case "--version":
            print(name)
            return 0
        default:
            FileHandle.standardError.write(Data("usage: \(name) mcp-headers | codex-refresh | bazel-setup\n".utf8))
            return 64
        }
    }

    private static func refreshCodex(_ environment: [String: String]) -> Int32 {
        guard let home = environment["CODEX_HOME"], !home.isEmpty else {
            print(CodexRefresh.Outcome(.failed, message: "CODEX_HOME isn't set").json.encoded())
            return 1
        }
        let outcome = CodexRefresh.run(home: home, environment: environment, post: post)
        print(outcome.json.encoded())
        return outcome.kind == .failed ? 1 : 0
    }

    /// The request sent, and its answer waited for.
    private static func post(_ request: CodexRefresh.Request) -> (status: Int, body: Data)? {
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

    /// The answer, handed from URLSession's queue.
    private final class Answered: Sendable {
        private let held = Mutex<(status: Int, body: Data)?>(nil)
        var value: (status: Int, body: Data)? { held.withLock { $0 } }
        func set(_ answer: (status: Int, body: Data)) { held.withLock { $0 = answer } }
    }
}

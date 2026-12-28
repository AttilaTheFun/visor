import Foundation
import Synchronization
import VisorProtocol

/// The models Claude Code and Codex last said they have, kept from one
/// launch of the server to the next: a server just started, whose agents
/// can't answer yet (the Sessions container still starting), offers those
/// rather than the fixed list a build was made with.
package enum KeptModels {
    /// The lists held now, written to `file` by agent.
    package static func save(to file: URL) {
        var lists: [String: ModelList] = [:]
        lists[AgentKind.claude.rawValue] = ClaudeHarness.asked.withLock { $0.taken }
        lists[AgentKind.codex.rawValue] = CodexHarness.asked.withLock { $0 }
        guard !lists.isEmpty, let data = try? JSONEncoder().encode(lists) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// The lists in `file` held, each where its agent hasn't answered since
    /// this launch. One that drops models then is still asked about twice.
    package static func load(from file: URL) {
        guard let data = try? Data(contentsOf: file), let lists = try? JSONDecoder().decode([String: ModelList].self, from: data) else { return }
        if let claude = lists[AgentKind.claude.rawValue], !claude.models.isEmpty {
            ClaudeHarness.asked.withLock { if $0.taken == nil { $0.taken = claude } }
        }
        if let codex = lists[AgentKind.codex.rawValue], !codex.models.isEmpty {
            CodexHarness.asked.withLock { if $0 == nil { $0 = codex } }
        }
    }
}

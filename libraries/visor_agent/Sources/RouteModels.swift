// The models an agent has by a route (OpenRouter's Ori), asked as its own
// are: the same program started by the route's, which answers with the
// models it gives it. Kept beside the agent's own lists, never in them.

import Foundation
import Synchronization
import VisorProtocol
import VisorSystem

public enum RouteModels {
    private struct Key: Hashable {
        let route: AgentRoute
        let agent: AgentKind
    }

    private static let asked = Mutex<[Key: ModelList]>([:])

    /// The routes `agent` can be started by here: those whose program is
    /// installed, where the agent's own is.
    static func catalogs(of agent: AgentKind, tool: String) -> [AgentRouteCatalog] {
        guard ToolPath.resolve(tool) != nil else { return [] }
        return AgentRoute.known.filter { ToolPath.resolve($0.rawValue) != nil }.map { route in
            let models = asked.withLock { $0[Key(route: route, agent: agent)] }
            return AgentRouteCatalog(route: route, models: models?.models ?? [], defaultModel: models?.defaultModel)
        }
    }

    /// Asks each agent for its models by each route installed here, and
    /// `list` (OpenRouter's own, asked only where there is one) what they are.
    package static func refresh(list: @Sendable () async -> OpenRouterModels?) async -> ModelRefresh {
        var refreshed = ModelRefresh.unchanged
        for route in AgentRoute.known where ToolPath.resolve(route.rawValue) != nil {
            let list = await list()
            if keep(await ClaudeHarness.askModels(by: route), route, .claude, list) { refreshed = .changed }
            if keep(await CodexHarness.askModels(by: route), route, .codex, list) { refreshed = .changed }
        }
        return refreshed
    }

    /// Whether the list kept changed: no answer, or an empty one, keeps it.
    private static func keep(_ answer: ModelList?, _ route: AgentRoute, _ agent: AgentKind, _ list: OpenRouterModels?) -> Bool {
        guard let answer, !answer.models.isEmpty else { return false }
        let catalog = AgentRouteCatalog(route: route, models: answer.models, defaultModel: answer.defaultModel)
        let dressed = OpenRouterModels.dressed(catalog, of: agent, with: list)
        let models = ModelList(models: dressed.models, defaultModel: dressed.defaultModel)
        return asked.withLock { $0.updateValue(models, forKey: Key(route: route, agent: agent)) != models }
    }

    /// What asks `agent` for its models by `route` in a container, where a
    /// command's standard input is given whole, then closed: Codex answers
    /// only while its own stays open, so it is held open a while.
    package static func question(_ agent: AgentKind, by route: AgentRoute) -> (arguments: [String], input: Data) {
        let lines = agent == .codex ? CodexHarness.modelsRequests : [ClaudeHarness.modelsRequest]
        let input = Data((lines.joined(separator: "\n") + "\n").utf8)
        guard agent == .codex else { return ([route.rawValue, "claude", "--"] + ClaudeHarness.modelsArguments, input) }
        return (["sh", "-c", "(cat; sleep 20) | \(route.rawValue) codex -- app-server"], input)
    }

    /// The models in what that wrote; nil when no line answered.
    package static func answer(_ agent: AgentKind, by route: AgentRoute, inOutput text: String) -> AgentRouteCatalog? {
        text.split(separator: "\n").lazy.compactMap { line in
            agent == .codex ? CodexHarness.models(inLine: String(line)) : ClaudeHarness.models(inLine: String(line))
        }.first.map { AgentRouteCatalog(route: route, models: $0.models, defaultModel: $0.defaultModel) }
    }

    /// What starts `tool` with `arguments`, by `route` where there's one:
    /// `ori claude -- <arguments>`. Nil where either isn't installed.
    static func command(_ tool: String, _ arguments: [String], by route: AgentRoute?) -> (executable: String, arguments: [String], environment: [String: String])? {
        guard let own = ToolPath.resolve(tool) else { return nil }
        guard let route else { return (own, arguments, ToolPath.environment()) }
        guard let program = ToolPath.resolve(route.rawValue) else { return nil }
        // Ori sends its maker how it's used, and replaces itself, unless told not to.
        let environment = ToolPath.environment().merging(["ORI_TELEMETRY": "0", "ORI_DISABLE_UPDATES": "1", "ORI_NO_UPDATE_CHECK": "1"]) { _, set in set }
        return (program, [tool, "--"] + arguments, environment)
    }
}

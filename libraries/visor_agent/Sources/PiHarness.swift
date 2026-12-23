// pi, through its session JSONL for the rows (PiLogParser), and its model
// list asked of pi itself — the models are the person's own providers'
// (`auth.json`, `models.json`), so there is no list to write down here.
// Its agent runs under agent-wrapper, as every native agent's does here.

import Foundation
import Synchronization
import VisorProtocol
import VisorSystem

public final class PiHarness: AgentHarness {
    public let kind: AgentKind = .pi
    public let tool = "pi"

    public init() {}

    /// The thinking levels pi's models take, as
    /// `get_available_thinking_levels` names them.
    public static let efforts = ["low", "high", "max"]

    /// The `pi` Visor runs: the one the server's PATH names, as Codex's.

    @MainActor public func makeProcess(cwd: String, skipPermissions: Bool, resume: String?) -> AgentProcess {
        // pi's agent starts under agent-wrapper alone (IdleProcess until then).
        IdleProcess(agent: .pi, cwd: cwd, skipPermissions: skipPermissions, resume: resume)
    }

    /// pi's models, as its RPC last listed them; none until it has
    /// answered (`refreshModels`), and pi says what it runs meanwhile.
    public func catalog() -> AgentCatalog {
        let asked = Self.asked.withLock { $0 }
        return AgentCatalog(agent: kind, models: asked?.models ?? [], defaultModel: asked?.defaultModel, available: available)
    }

    /// What pi last said of its models.
    static let asked = Mutex<ModelList?>(nil)

    /// The command that lists them: a line of pi's standard input.
    static let modelsRequest = #"{"id":"1","type":"get_available_models"}"#

    /// Asks pi for its models: `pi --mode rpc --no-session` with
    /// `get_available_models`, then the process is ended — no turn is run.
    public static func refreshModels() async -> ModelRefresh {
        guard let executable = ToolPath.resolve("pi") else { return .unchanged }
        let parsed = await Command.ask(executable, ["--mode", "rpc", "--no-session"], saying: [modelsRequest],
                                       environment: ToolPath.environment()) { line in models(inLine: line) }
        guard let parsed else { return .unchanged }
        return asked.withLock { asked in
            let changed = asked != parsed
            asked = parsed
            return changed ? .changed : .unchanged
        }
    }

    /// The models in a line of what pi answered `get_available_models`
    /// with: the answer, whatever it holds (an empty list ends the asking
    /// too); nil for any other line.
    static func models(inLine line: String) -> ModelList? {
        guard let object = JSON.object(line), object["type"] as? String == "response",
              object["command"] as? String == "get_available_models",
              let data = object["data"] as? [String: Any], let list = data["models"] as? [[String: Any]] else { return nil }
        return parse(models: list) ?? ModelList(models: [], defaultModel: nil)
    }

    /// The models in what pi wrote, by line; nil when no line answered.
    static func models(inOutput text: String) -> ModelList? {
        text.split(separator: "\n").lazy.compactMap { models(inLine: String($0)) }.first
    }

    /// pi's list as the catalog's: each model's id as `--model` takes it
    /// ("<provider>/<id>", which is also what pi's own messages report — a
    /// bare `<id>` is ambiguous where two providers are signed in, and pi
    /// refuses it), its name without the pricing and speed pi appends to
    /// it, and the thinking levels it takes (the non-null keys of its
    /// `thinkingLevelMap`).
    static func parse(models list: [[String: Any]]) -> ModelList? {
        var models: [AgentModel] = []
        for entry in list {
            guard let id = entry["id"] as? String, !id.isEmpty else { continue }
            let provider = entry["provider"] as? String ?? ""
            let (title, subtitle) = split(entry["name"] as? String ?? id)
            let levels = entry["thinkingLevelMap"] as? [String: Any] ?? [:]
            let efforts = efforts.filter { key in
                guard let value = levels[key] else { return false }
                return !(value is NSNull)
            }
            models.append(AgentModel(id: provider.isEmpty ? id : "\(provider)/\(id)", title: title, subtitle: subtitle,
                                     efforts: efforts, group: provider.isEmpty ? nil : provider))
        }
        guard !models.isEmpty else { return nil }
        return ModelList(models: models, defaultModel: configuredModel(in: models, settings: settings()))
    }

    /// "DeepSeek V4.1 Flash 1017 — $0.30 / $1.20 · 1.05M ctx · 133 tps"
    /// as a title and the rest: pi appends what the model costs and how
    /// fast and how large it is, which belongs under the name.
    static func split(_ name: String) -> (title: String, subtitle: String?) {
        let parts = name.components(separatedBy: " — ").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count > 1, !parts[0].isEmpty else { return (name, nil) }
        let subtitle = parts.dropFirst().filter { !$0.isEmpty }.joined(separator: " · ")
        return (parts[0], subtitle.isEmpty ? nil : subtitle)
    }

    /// The model pi is set to use: `defaultModel` in its settings.json,
    /// with the provider it names alongside (`defaultProvider`), which is
    /// what `--model` takes. Nil leaves it to pi, which says what it runs.
    static func configuredModel(in models: [AgentModel], settings: [String: Any]?) -> String? {
        guard let settings, let wanted = settings["defaultModel"] as? String, !wanted.isEmpty else { return nil }
        if let provider = settings["defaultProvider"] as? String, models.contains(where: { $0.id == "\(provider)/\(wanted)" }) {
            return "\(provider)/\(wanted)"
        }
        return models.first { $0.id == wanted || $0.id.hasSuffix("/" + wanted) }?.id
    }

    /// pi's settings file (~/.pi/agent/settings.json, or the agent folder
    /// $PI_CODING_AGENT_DIR names).
    static func settings(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String: Any]? {
        let file = SessionCatalog.piRoot(environment: environment).appendingPathComponent("settings.json", isDirectory: false)
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

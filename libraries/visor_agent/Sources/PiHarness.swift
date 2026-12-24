// pi's rows come from its session JSONL (PiLogParser). Its models are the
// person's own providers' (`auth.json`, `models.json`), so they are asked of
// pi itself rather than listed here.

import Foundation
import Synchronization
import VisorProtocol
import VisorSystem

public final class PiHarness: AgentHarness {
    public let kind: AgentKind = .pi
    public let tool = "pi"

    public init() {}

    /// The thinking levels pi's models can take.
    public static let efforts = ["low", "high", "max"]

    @MainActor public func makeProcess(cwd: String, skipPermissions: Bool, resume: String?) -> AgentProcess {
        IdleProcess(agent: .pi, cwd: cwd, skipPermissions: skipPermissions, resume: resume)
    }

    /// The models pi last listed; none until `refreshModels` has an answer.
    public func catalog() -> AgentCatalog {
        let asked = Self.asked.withLock { $0 }
        return AgentCatalog(agent: kind, models: asked?.models ?? [], defaultModel: asked?.defaultModel, available: available)
    }

    static let asked = Mutex<ModelList?>(nil)

    static let modelsRequest = #"{"id":"1","type":"get_available_models"}"#

    /// Asks `pi --mode rpc --no-session` for `get_available_models`, then
    /// ends it; no turn is run.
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

    /// The answer to `get_available_models` (an empty list is an answer);
    /// nil for any other line.
    static func models(inLine line: String) -> ModelList? {
        guard let object = JSON.object(line), object["type"] as? String == "response",
              object["command"] as? String == "get_available_models",
              let data = object["data"] as? [String: Any], let list = data["models"] as? [[String: Any]] else { return nil }
        return parse(models: list) ?? ModelList(models: [], defaultModel: nil)
    }

    /// Ids are "<provider>/<id>": a bare `<id>` is ambiguous when two
    /// providers are signed in, and pi refuses it. Thinking levels are the
    /// non-null keys of `thinkingLevelMap`.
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

    /// Splits "DeepSeek V4.1 Flash 1017 — $0.30 / $1.20 · 1.05M ctx · 133 tps"
    /// into the name and the price and speed pi appends to it.
    static func split(_ name: String) -> (title: String, subtitle: String?) {
        let parts = name.components(separatedBy: " — ").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count > 1, !parts[0].isEmpty else { return (name, nil) }
        let subtitle = parts.dropFirst().filter { !$0.isEmpty }.joined(separator: " · ")
        return (parts[0], subtitle.isEmpty ? nil : subtitle)
    }

    /// `defaultModel` from pi's settings.json, qualified by `defaultProvider`.
    /// Nil leaves the choice to pi.
    static func configuredModel(in models: [AgentModel], settings: [String: Any]?) -> String? {
        guard let settings, let wanted = settings["defaultModel"] as? String, !wanted.isEmpty else { return nil }
        if let provider = settings["defaultProvider"] as? String, models.contains(where: { $0.id == "\(provider)/\(wanted)" }) {
            return "\(provider)/\(wanted)"
        }
        return models.first { $0.id == wanted || $0.id.hasSuffix("/" + wanted) }?.id
    }

    static func settings(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String: Any]? {
        let file = SessionCatalog.piRoot(environment: environment).appendingPathComponent("settings.json", isDirectory: false)
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

// The models Antigravity (`agy`) offers the account signed in to it, asked
// as an editor asks: over the Agent Client Protocol (`agy acp`), whose new
// session says its options (`configOptions`), the model and how hard it
// thinks among them. Only its own answer is offered; Visor adds none.

import Foundation
import VisorProtocol

package enum AntigravityModels {
    /// Its two requests, a line each: the protocol's opening, then a session
    /// in `folder`, which no turn is ever sent to.
    package static func requests(folder: String) -> [String] {
        [["jsonrpc": "2.0", "id": 1, "method": "initialize",
          "params": ["protocolVersion": 1, "clientCapabilities": [String: Any](), "clientInfo": ["name": "visor", "version": "1"]] as [String: Any]],
         ["jsonrpc": "2.0", "id": 2, "method": "session/new", "params": ["cwd": folder, "mcpServers": [Any]()] as [String: Any]]]
            .compactMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes]) }
            .map { String(decoding: $0, as: UTF8.self) }
    }

    /// The models in what it wrote; nil until the session has answered. An
    /// answer that is an error, or names none, has none.
    package static func answer(inOutput text: String) -> ModelList? {
        for line in text.split(separator: "\n") {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], object["id"] as? Int == 2,
                  object["method"] == nil else { continue }
            let options = (object["result"] as? [String: Any])?["configOptions"] as? [[String: Any]] ?? []
            func option(_ category: String) -> [String: Any]? { options.first { $0["category"] as? String == category } }
            // In one list, or in groups of them.
            func choices(_ option: [String: Any]?) -> [[String: Any]] {
                (option?["options"] as? [[String: Any]] ?? []).flatMap { ($0["options"] as? [[String: Any]]) ?? [$0] }
            }
            let model = option("model"), thinking = option("thought_level")
            let current = model?["currentValue"] as? String
            // How hard it thinks is said for the model it is on alone.
            let efforts = choices(thinking).compactMap { $0["value"] as? String }
            let models = choices(model).compactMap { choice -> AgentModel? in
                guard let id = choice["value"] as? String, !id.isEmpty else { return nil }
                return AgentModel(id: id, title: choice["name"] as? String ?? id, subtitle: choice["description"] as? String,
                                  efforts: id == current ? efforts : [], defaultEffort: id == current ? thinking?["currentValue"] as? String : nil)
            }
            return ModelList(models: models, defaultModel: current)
        }
        return nil
    }
}

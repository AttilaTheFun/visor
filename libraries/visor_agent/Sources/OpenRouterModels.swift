// What OpenRouter says of its models in its public list: who makes each,
// what it costs, and whether its weights are open. An agent started by Ori
// answers with several hundred models, by name alone; with this its list
// has a few in front (its own, and the open ones used most) and each
// says its maker and price. It adds no model the agent didn't name, and
// changes no default: a model is only ever switched to by the person.
//
// Asked with no key and nothing of this computer's, only where Ori is.

import Foundation
import VisorProtocol

package struct OpenRouterModels: Equatable, Sendable {
    struct Model: Equatable, Sendable {
        var id: String
        /// "Z.ai: GLM 5.3": the maker, then the name.
        var name: String
        var openWeights: Bool
        /// It can call tools: an agent's needs to.
        var tools: Bool
        /// Dollars a million tokens; nil where it varies (a router).
        var input: Double?
        var output: Double?
        var context: Int?
        /// A provider runs it that keeps nothing it's sent.
        var keepsNothing = true
        /// OpenAI's or Anthropic's own (OpenRouterPrivacy.isFirstParty).
        var isFirstParty: Bool {
            (id.hasPrefix("anthropic/") || id.hasPrefix("openai/")) && !id.hasPrefix("openai/gpt-oss")
        }
    }

    /// The most used first.
    var models: [Model]
    private var byID: [String: Model] = [:]
    private var byName: [String: Model] = [:]

    /// Where the public list is, the most used first.
    package static let address = "https://openrouter.ai/api/v1/models?sort=top-weekly"

    /// Where the public list of the endpoints that keep nothing is.
    package static let keepingNothingAddress = "https://openrouter.ai/api/v1/endpoints/zdr"

    /// How many models an agent lists before most are put behind All Models.
    static let short = 12
    /// How many of its own maker's a Codex list has in front.
    static let ownInFront = 5
    /// How many open models are put forward, each of another maker.
    static let openInFront = 8

    /// `data`: the list's JSON; nil when it isn't one.
    package init?(_ data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = object["data"] as? [[String: Any]] else { return nil }
        models = list.compactMap { entry in
            guard let id = entry["id"] as? String, let name = entry["name"] as? String else { return nil }
            let pricing = entry["pricing"] as? [String: Any] ?? [:]
            return Model(id: id, name: name, openWeights: entry["is_open_weight"] as? Bool ?? false,
                         tools: (entry["supported_parameters"] as? [String] ?? []).contains("tools"),
                         input: Self.million(pricing["prompt"]), output: Self.million(pricing["completion"]), context: entry["context_length"] as? Int)
        }
        guard !models.isEmpty else { return nil }
        index()
    }

    /// As it is for the Sessions container's agents, whose requests run only
    /// at providers that keep nothing, but for Anthropic's and OpenAI's own
    /// models (agent-proxy's OpenRouterPrivacy): without the models no such
    /// provider runs, each other one at the least such a provider asks for
    /// it. `data`: the list of those endpoints; nil when it isn't one.
    package func keepingNothing(_ data: Data) -> OpenRouterModels? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let endpoints = object["data"] as? [[String: Any]], !endpoints.isEmpty else { return nil }
        var least: [String: (input: Double, output: Double)] = [:]
        // Not the cheaper, slower or dearer, faster tiers, which a request
        // gets only by asking.
        for endpoint in endpoints where !(endpoint["service_tier"] is String) {
            guard let id = endpoint["model_id"] as? String, let pricing = endpoint["pricing"] as? [String: Any],
                  let input = Self.million(pricing["prompt"]), let output = Self.million(pricing["completion"]) else { continue }
            if let before = least[id], before.input + before.output <= input + output { continue }
            least[id] = (input, output)
        }
        var list = self
        list.models = models.map { model in
            guard !model.isFirstParty else { return model }
            var model = model
            if let price = least[model.id] {
                (model.input, model.output) = (price.input, price.output)
            } else {
                model.keepsNothing = false
            }
            return model
        }
        list.index()
        return list
    }

    private mutating func index() {
        byID = Dictionary(models.map { ($0.id, $0) }) { first, _ in first }
        byName = Dictionary(models.map { (Self.plain($0.name), $0) }) { first, _ in first }
    }

    /// Dollars a million tokens, of a price a token; nil where it varies.
    private static func million(_ price: Any?) -> Double? {
        (price as? String).flatMap(Double.init).flatMap { $0 < 0 ? nil : $0 * 1_000_000 }
    }

    /// "Anthropic: Claude Opus 5.6" and "Opus 5.6" alike.
    private static func plain(_ name: String) -> String {
        let name = split(name).name.lowercased()
        return name.hasPrefix("claude ") ? String(name.dropFirst("claude ".count)) : name
    }

    /// "Z.ai: GLM 5.3" as its maker and its name.
    private static func split(_ name: String) -> (maker: String?, name: String) {
        guard let colon = name.range(of: ": ") else { return (nil, name) }
        return (String(name[..<colon.lowerBound]), String(name[colon.upperBound...]))
    }

    private func known(_ model: AgentModel) -> Model? {
        let id = model.id.split(separator: "[").first.map(String.init) ?? model.id
        return byID[id] ?? byName[Self.plain(model.title)]
    }

    /// `catalog`, as `agent` answered by Ori, with each model's maker and
    /// price from `list` (nil: not had; the makers its names say are told
    /// apart all the same), and a long one with a few in front.
    package static func dressed(_ catalog: AgentRouteCatalog, of agent: AgentKind, with list: OpenRouterModels?) -> AgentRouteCatalog {
        var catalog = catalog
        var kept = 0
        catalog.models = catalog.models.compactMap { model in
            let known = list?.known(model)
            // One that can't call tools (a picture's, a song's) can't be an agent's.
            // Nor can one its requests would find no provider for.
            if let known, model.id != catalog.defaultModel {
                if !known.tools { return nil }
                // OpenRouter's own routers aren't a model with providers.
                if !known.keepsNothing {
                    if !known.id.hasPrefix("openrouter/") { kept += 1 }
                    return nil
                }
            }
            return dressed(model, known)
        }
        if kept > 0 {
            catalog.leftOut = (kept == 1 ? "1 more model isn't" : "\(kept) more models aren't")
                + " offered here: every provider at OpenRouter that runs \(kept == 1 ? "it" : "them") may keep what it's sent."
        }
        guard catalog.models.count > short else { return catalog }

        let open = Set(list.map { $0.openChoices(among: Set(catalog.models.map(\.id))) } ?? [])
        let maker = catalog.models.first { $0.id == catalog.defaultModel }?.group
        var own: [AgentModel] = [], others: [String: AgentModel] = [:], rest: [AgentModel] = []
        for var model in catalog.models {
            // Claude Code's own go by a short name ("opus"); Codex's are its
            // default's maker's, the newest first.
            let isOwn = agent == .claude ? !model.id.contains("/") && !model.id.hasPrefix("claude-")
                : model.group == maker && maker != nil && own.count < ownInFront
            if isOwn || model.id == catalog.defaultModel {
                own.append(model)
            } else if open.contains(model.id) {
                others[model.id] = model
            } else {
                model.listed = false
                rest.append(model)
            }
        }
        let inOrder = list?.models.compactMap { others[$0.id] } ?? []
        // Nothing in front would leave a picker empty.
        guard !(own + inOrder).isEmpty else { return catalog }
        catalog.models = own + inOrder + rest
        return catalog
    }

    /// The open models put forward: the most used that the agent has, one of
    /// each maker, none a variant ("…:free") of another.
    private func openChoices(among ids: Set<String>) -> [String] {
        var makers: Set<String> = [], chosen: [String] = []
        for model in models where model.openWeights && model.tools && ids.contains(model.id)
            && !model.id.contains(":") && !model.id.hasPrefix("~") && chosen.count < Self.openInFront {
            if makers.insert(Self.split(model.name).maker ?? model.id).inserted { chosen.append(model.id) }
        }
        return chosen
    }

    private static func dressed(_ model: AgentModel, _ known: Model?) -> AgentModel {
        var model = model
        let named = split(model.title)
        model.title = named.name
        model.group = named.maker ?? known.flatMap { split($0.name).maker }
        guard let known else { return model }
        // OpenRouter's own words on a model are a paragraph; its size does.
        let about = model.id.contains("/") ? known.context.map(size) : model.subtitle
        model.subtitle = [price(known), known.openWeights ? "Open weights" : nil, about].compactMap { $0 }.joined(separator: " · ")
        return model
    }

    /// "$0.45 in, $2 out per million tokens".
    static func price(_ model: Model) -> String {
        guard let input = model.input, let output = model.output else { return "Price varies" }
        if input == 0, output == 0 { return "Free" }
        return "\(dollars(input)) in, \(dollars(output)) out per million tokens"
    }

    /// "$2", "$0.45", "$0.035": what's there, to a tenth of a cent.
    private static func dollars(_ amount: Double) -> String {
        let thousandths = Int((amount * 1000).rounded())
        guard thousandths > 0 else { return amount > 0 ? "under $0.001" : "$0" }
        var cents = String(thousandths % 1000)
        cents = String(repeating: "0", count: 3 - cents.count) + cents
        while cents.hasSuffix("0") { cents.removeLast() }
        if cents.count == 1 { cents += "0" }
        return "$\(thousandths / 1000)" + (cents.isEmpty ? "" : "." + cents)
    }

    private static func size(_ tokens: Int) -> String {
        tokens >= 1_000_000 ? "\(tokens / 1_000_000)M context" : "\(tokens / 1000)K context"
    }
}

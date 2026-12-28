import Foundation
import Testing
@testable import VisorAgent
@testable import VisorProtocol

/// The models an agent has by Ori, with OpenRouter's public list beside them.
@Suite struct OpenRouterModelsTests {
    private static func entry(_ id: String, _ name: String, open: Bool = false, tools: Bool = true, _ input: String = "0.00000045",
                              _ output: String = "0.000002") -> [String: Any] {
        ["id": id, "name": name, "is_open_weight": open, "supported_parameters": tools ? ["tools", "seed"] : ["seed"],
         "pricing": ["prompt": input, "completion": output], "context_length": 1_048_576]
    }

    /// The most used first.
    private let list: OpenRouterModels

    init() throws {
        var data = [
            Self.entry("z-ai/glm-5.3-flash", "Z.ai: GLM 5.3 Flash", open: true, "0.000000075", "0.00000025"),
            Self.entry("anthropic/claude-opus-5.6", "Anthropic: Claude Opus 5.6", "0.000004", "0.00002"),
            Self.entry("z-ai/glm-5.3", "Z.ai: GLM 5.3", open: true),
            Self.entry("nvidia/nemotron:free", "NVIDIA: Nemotron (free)", open: true, "0", "0"),
            Self.entry("qwen/qwen4", "Qwen: Qwen4", open: true, "0.00000002", "0.00000015"),
            Self.entry("not/offered", "Not: Offered", open: true),
            Self.entry("google/lyria-4", "Google: Lyria 4", open: true, tools: false),
            Self.entry("openrouter/auto", "Auto Router", "-1", "-1"),
        ]
        data += (0..<8).map { Self.entry("openai/gpt-\($0)", "OpenAI: GPT-\($0)") }
        list = try #require(OpenRouterModels(try JSONSerialization.data(withJSONObject: ["data": data])))
    }

    private func model(_ id: String, _ title: String, _ subtitle: String? = nil) -> AgentModel {
        AgentModel(id: id, title: title, subtitle: subtitle, efforts: ["high"])
    }

    private var claude: AgentRouteCatalog {
        AgentRouteCatalog(route: .ori, models: [
            model("claude-opus-5", "Anthropic: Claude Opus 5"), model("google/lyria-4", "Google: Lyria 4"),
            model("qwen/qwen4", "Qwen: Qwen4", "1M context"), model("opus", "Opus 5.6", "Deep, careful work"),
            model("z-ai/glm-5.3", "Z.ai: GLM 5.3"), model("z-ai/glm-5.3-flash", "Z.ai: GLM 5.3 Flash"),
            model("nvidia/nemotron:free", "NVIDIA: Nemotron (free)"), model("openrouter/auto", "Auto Router"),
        ] + (0..<8).map { model("openai/gpt-\($0)", "OpenAI: GPT-\($0)") }, defaultModel: "opus")
    }

    @Test func aLongListHasItsOwnAndTheMostUsedOpenModelsInFront() {
        let dressed = OpenRouterModels.dressed(claude, of: .claude, with: list)
        #expect(dressed.models.filter(\.listed).map(\.id) == ["opus", "z-ai/glm-5.3-flash", "qwen/qwen4"], "one of each maker, no variant")
        #expect(dressed.models.prefix(3).filter(\.listed).count == 3 && dressed.defaultModel == "opus", "the default as the agent had it")
        #expect(Set(dressed.models.map(\.id)) == Set(claude.models.map(\.id)).subtracting(["google/lyria-4"]), "no others; none without tools")
        #expect(dressed.models.filter { $0.efforts == ["high"] }.count == dressed.models.count && dressed.leftOut == nil)
    }

    @Test func eachSaysItsMakerAndPrice() {
        let dressed = OpenRouterModels.dressed(claude, of: .claude, with: list)
        func said(_ id: String) -> [String?] { dressed.models.first { $0.id == id }.map { [$0.group, $0.title, $0.subtitle] } ?? [] }
        #expect(said("z-ai/glm-5.3") == ["Z.ai", "GLM 5.3", "$0.45 in, $2 out per million tokens · Open weights · 1M context"])
        #expect(said("z-ai/glm-5.3-flash")[2] == "$0.075 in, $0.25 out per million tokens · Open weights · 1M context")
        #expect(said("opus") == ["Anthropic", "Opus 5.6", "$4 in, $20 out per million tokens · Deep, careful work"])
        #expect(said("nvidia/nemotron:free")[2] == "Free · Open weights · 1M context")
        #expect(said("openrouter/auto")[2] == "Price varies · 1M context")
    }

    /// In the container, where requests run only at providers that keep
    /// nothing: what none of them runs isn't offered, and the price is the
    /// least of theirs. Anthropic's and OpenAI's own are as they were.
    @Test func theContainersKeepNothing() throws {
        func endpoint(_ id: String, _ input: String, _ output: String) -> [String: Any] {
            ["model_id": id, "pricing": ["prompt": input, "completion": output]]
        }
        var flex = endpoint("z-ai/glm-5.3", "0.0000005", "0.000001")
        flex["service_tier"] = "flex"
        let endpoints = ["data": [flex, endpoint("z-ai/glm-5.3", "0.000002", "0.000006"), endpoint("z-ai/glm-5.3", "0.000001", "0.000003")]]
        let contained = try #require(list.keepingNothing(try JSONSerialization.data(withJSONObject: endpoints)))
        var long = claude
        long.models += (0..<5).map { model("new/one-\($0)", "New: One \($0)") }
        let dressed = OpenRouterModels.dressed(long, of: .claude, with: contained)
        #expect(dressed.models.filter(\.listed).map(\.id) == ["opus", "z-ai/glm-5.3"])
        #expect(!dressed.models.contains { ["qwen/qwen4", "openrouter/auto", "nvidia/nemotron:free"].contains($0.id) })
        #expect(dressed.models.contains { $0.id == "openai/gpt-3" })
        #expect(dressed.leftOut?.hasPrefix("3 more models aren't offered here") == true, "\(dressed.leftOut ?? "")")
        var catalog = AgentCatalog(agent: .claude, models: [])
        catalog.routes = [dressed]
        let read = AgentCatalog(json: catalog.json)
        #expect(read?.routes == [dressed] && read?.by(.ori).leftOut == dressed.leftOut, "the same over the wire")
        #expect(dressed.models.first { $0.id == "z-ai/glm-5.3" }?.subtitle?.hasPrefix("$1 in, $3 out") == true)
        #expect(list.keepingNothing(Data("{}".utf8)) == nil)
    }

    @Test func codexHasItsDefaultsMakersNewestInFront() {
        var codex = claude
        codex.models.removeAll { $0.id == "opus" }
        codex.defaultModel = "openai/gpt-0"
        let dressed = OpenRouterModels.dressed(codex, of: .codex, with: list)
        #expect(dressed.models.filter(\.listed).map(\.id)
            == (0..<5).map { "openai/gpt-\($0)" } + ["z-ai/glm-5.3-flash", "qwen/qwen4"])
    }

    /// Without the public list each still says its maker, and a short list
    /// stays whole.
    @Test func withoutTheListTheMakersAreStillSaid() {
        let dressed = OpenRouterModels.dressed(claude, of: .claude, with: nil)
        #expect(dressed.models.first { $0.id == "z-ai/glm-5.3" }?.group == "Z.ai" && dressed.models.filter(\.listed).map(\.id) == ["opus"])
        let short = AgentRouteCatalog(route: .ori, models: [model("a/b", "A: B"), model("c/d", "D")])
        let whole = OpenRouterModels.dressed(short, of: .claude, with: nil)
        #expect(whole.models.filter(\.listed).count == 2 && whole.leftOut == nil)
        #expect(OpenRouterModels(Data("{}".utf8)) == nil && OpenRouterModels(Data("no".utf8)) == nil)
    }

    /// A dated name the agent reports is the longest one it starts with.
    @Test func aReportedNameIsItsOwnModel() {
        let catalog = AgentCatalog(agent: .claude, models: [model("z-ai/glm-5.3", "GLM 5.3"), model("z-ai/glm-5.3-flash", "GLM 5.3 Flash")])
        #expect(catalog.model(matching: "z-ai/glm-5.3-flash-1224")?.title == "GLM 5.3 Flash")
    }
}

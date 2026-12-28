import Foundation
import NIOHTTP1

// Which providers a request to OpenRouter may run at (docs/containers.md,
// "Who sees what an agent sends"). The same model often runs at several,
// and some keep what they're sent or train on it, so each request that runs
// a model says, in OpenRouter's own `provider` preferences:
//
// - for every model, only providers that don't collect what they're sent
//   for training (`data_collection: "deny"`);
// - and only those that keep nothing (`zdr: true`), except for Anthropic's
//   and OpenAI's own models. Some of those (Claude Opus 5.6) have no provider
//   that keeps nothing, and a session of Claude Code's or Codex's own
//   already goes to the same companies on the same terms.
//
// Put on here, not asked of the harness: Ori has no setting for it, and an
// agent can't take it off. OpenRouter answers an error, never another
// provider, where none is left. The owner's account and key may be
// stricter: OpenRouter takes the strictest.
enum OpenRouterPrivacy {
    struct Refusal: Error, Equatable {
        let status: HTTPResponseStatus
        let words: String
    }

    /// The requests that run a model.
    static let paths: Set<String> = ["/api/v1/messages", "/api/v1/responses"]
    /// The longest such request read: a long conversation with its pictures.
    static let longest = 64 * 1024 * 1024

    static let tooLong = Refusal(status: .payloadTooLarge, words: "This request is too long for Visor to pass on to OpenRouter.")

    /// `body` with those preferences, as sent on: the rest as it came, byte
    /// for byte (a provider's prompt cache goes by it), unless it had
    /// preferences of its own, which keep all but these.
    static func asked(_ body: [UInt8], encoding: String?) -> Result<[UInt8], Refusal> {
        guard encoding == nil || encoding?.lowercased() == "identity" else {
            return .failure(Refusal(status: .unsupportedMediaType, words: "Visor can't read a compressed request, so it wasn't sent to OpenRouter."))
        }
        guard var request = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any], let start = body.firstIndex(of: UInt8(ascii: "{")) else {
            return .failure(Refusal(status: .badRequest, words: "Visor can't read this request, so it wasn't sent to OpenRouter."))
        }
        // Said twice, it could mean one thing here and another at OpenRouter.
        guard !saysTwice(["model", "models", "fallbacks", "provider"], in: body) else {
            return .failure(Refusal(status: .badRequest, words: "This request names its model or provider twice, so it wasn't sent to OpenRouter."))
        }
        let keepsNothing = !isFirstParty(request)
        guard request["provider"] == nil else {
            var provider = request["provider"] as? [String: Any] ?? [:]
            provider["data_collection"] = "deny"
            if keepsNothing { provider["zdr"] = true }
            request["provider"] = provider
            guard let bytes = try? JSONSerialization.data(withJSONObject: request, options: [.sortedKeys, .withoutEscapingSlashes]) else {
                return .failure(Refusal(status: .badRequest, words: "Visor can't read this request, so it wasn't sent to OpenRouter."))
            }
            return .success(Array(bytes))
        }
        let preferences = #""provider":{"data_collection":"deny""# + (keepsNothing ? #","zdr":true}"# : "}") + (request.isEmpty ? "" : ",")
        return .success(Array(body[...start]) + Array(preferences.utf8) + Array(body[(start + 1)...]))
    }

    /// Whether `body`, an object `JSONSerialization` could read, has one of
    /// `names` more than once among its own keys, however they're written
    /// (`"mod\u0065l"`); true too for one that isn't UTF-8, which this can't tell.
    static func saysTwice(_ names: Set<String>, in body: [UInt8]) -> Bool {
        guard !body.contains(0) else { return true }
        var seen: Set<String> = [], depth = 0, index = 0
        // Whether the next string is a key: after the object's `{` or a `,` in it.
        var key = false
        while index < body.count {
            switch body[index] {
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                key = depth == 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                key = false
            case UInt8(ascii: ","): key = depth == 1
            case UInt8(ascii: "\""):
                let start = index
                index += 1
                while index < body.count, body[index] != UInt8(ascii: "\"") { index += body[index] == UInt8(ascii: "\\") ? 2 : 1 }
                guard index < body.count else { return true }
                if key {
                    guard let name = (try? JSONSerialization.jsonObject(with: Data(body[start...index]), options: .fragmentsAllowed)) as? String else { return true }
                    if names.contains(name), !seen.insert(name).inserted { return true }
                }
                key = false
            default: break
            }
            index += 1
        }
        return false
    }

    /// Whether it can only run a model of Anthropic's or OpenAI's own, which
    /// they and the clouds they sell through run. Not OpenAI's open models,
    /// which anyone does, nor a request with other models to fall back on.
    private static func isFirstParty(_ request: [String: Any]) -> Bool {
        guard request["models"] == nil, request["fallbacks"] == nil, let model = request["model"] as? String else { return false }
        let name = model.hasPrefix("~") ? String(model.dropFirst()) : model
        if name.hasPrefix("openai/gpt-oss") || name.hasPrefix("gpt-oss") { return false }
        return ["anthropic/", "openai/", "claude-", "gpt-"].contains { name.hasPrefix($0) }
    }
}

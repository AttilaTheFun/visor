// The owner's OpenRouter key on this Mac (OpenRouterKeyStore): checked with
// OpenRouter before it's kept, and asked about for Settings. Given to
// agent-proxy for the Sessions container's streams alone
// (OpenRouterGateway), never written anywhere else, never logged.

import Foundation
import VisorAgentProxyHost
import VisorServer

enum OwnerOpenRouter {
    static let store = MacSecrets.openRouterKey()

    /// How it stands, for Settings.
    enum Standing: Equatable {
        case none
        case kept(OpenRouterKeyStatus)
        /// Kept, and what's wrong or not known.
        case trouble(String)
    }

    static func standing() async -> Standing {
        switch store.kept() {
        case .none: return .none
        case .unreadable(let why): return .trouble("the keychain didn't say whether a key is kept: \(why)")
        case .key(let key):
            // One turned down is asked about again by a request, or replaced.
            guard !store.isTurnedDown else { return .trouble(turnedDown) }
            do throws(OpenRouterKeyStatus.Refusal) {
                return .kept(try await status(key))
            } catch {
                return .trouble(store.isTurnedDown ? turnedDown : error.description)
            }
        }
    }

    private static let turnedDown = "OpenRouter turns the key down: paste a new one, or remove it"

    /// What OpenRouter says of `key`.
    private static func status(_ key: String) async throws(OpenRouterKeyStatus.Refusal) -> OpenRouterKeyStatus {
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/key")!)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.visorEphemeral.data(for: request, delegate: NoRedirects()),
              let status = (response as? HTTPURLResponse)?.statusCode else { throw .init("OpenRouter can't be reached. Try again.") }
        if status == 401 { store.answered(key, taken: false) }
        return try OpenRouterKeyStatus.read(status: status, body: data)
    }

    /// `typed` checked, then kept in place of any before it.
    static func keep(_ typed: String) async throws(OpenRouterKeyStatus.Refusal) {
        let key = try OpenRouterKeyStatus.key(typed)
        _ = try await status(key)
        if let problem = store.keep(key) { throw .init(problem) }
        ServerPlatform.current.log("openrouter: a key was set for the Sessions container, from Settings on this Mac")
    }

    static func remove() -> Bool {
        let done = store.remove()
        ServerPlatform.current.log("openrouter: the Sessions container's key " + (done ? "was removed" : "couldn't be removed"))
        return done
    }
}

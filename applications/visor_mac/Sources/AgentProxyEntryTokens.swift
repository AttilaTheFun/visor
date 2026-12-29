// The entries' tokens as Settings keeps them on this Mac: typed once, straight
// into the server's keychain service, as `Visor agent-proxy secret-set` puts
// them there, over no API, so no other device can send or read one.
// agent-proxy takes a new one within a minute.

import Foundation
import VisorServer
import VisorServerApple

enum AgentProxyEntryTokens {
    /// The token's name for the entry `name`.
    static func tokenName(_ name: String) -> String { "entries/" + name }

    /// `typed` kept as `token`'s value; why not, or nil.
    static func keep(_ typed: String, as token: String) -> String? {
        let value = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "Paste a token first." }
        guard value.utf8.count <= 16 << 10, !value.contains(where: \.isWhitespace) else { return "That isn't a token: it's one word." }
        guard AgentProxySettings.importableName(token) == token else { return "\(token) can't name a token." }
        let secrets = KeychainSecrets(service: MacPlaces.serverService), key = AgentProxySettings.secretKey(token)
        secrets.set(key, value)
        guard case .found(let kept) = secrets.lookup(key), kept == value else { return "The keychain didn't keep the token." }
        return nil
    }

    /// An entry's own token removed; one of another name (another entry's, an
    /// older upstream's) is left.
    static func forget(entry name: String, token: String?) {
        guard token == tokenName(name) else { return }
        KeychainSecrets(service: MacPlaces.serverService).set(AgentProxySettings.secretKey(tokenName(name)), nil)
    }
}

// The server's keychain items (MacPlaces' server service), as every process
// of Visor.app's reads them: the app's and the server agent's (`Visor
// --server`, the same executable, so the same signature and entitlements).
// The app key (MacAppKey) is in the data-protection keychain under the
// app's own access group where the build has one (a Developer ID build,
// with its profile), so no other process of the user's can ask for it
// (NCH's review of visor#471); moved there from the login keychain the
// first time it's read. Without the group (a build signed ad hoc) it stays
// in the login keychain, as the log says. So is the admin token itself
// (0.65), which `Visor admin-token` prints (MacAdminTokenCommand). The
// other items stay there for now.

import Foundation
import VisorAgentProxyHost
import VisorServer
import VisorServerApple

enum MacSecrets {
    /// This process's keychain never asks the person (KeychainSecrets+NoDialogs):
    /// an item that doesn't trust this build is refused at once, and said in
    /// the log by name, rather than wait on a dialog behind a frozen window.
    /// The app's and the server agent's; the commands a person runs in a
    /// terminal (`agent-proxy …`, `admin-token`) still ask.
    static func neverAsk() {
        let done = KeychainSecrets.neverAsk()
        KeychainSecrets.refused = { _, why in ServerPlatform.current.log("keychain: " + why) }
        if !done { NSLog("Visor: the keychain couldn't be told never to ask: a dialog may still come") }
    }

    /// The items kept in the data-protection keychain when the build can:
    /// the app key, the admin token itself (`Visor admin-token`), and the
    /// admin container's relay token, which no other process of the user's
    /// may ask for (the admin containers' design).
    static let protectedNames: Set<String> = [MacAppKey.name, VisorServer.adminTokenSecret,
                                              AgentProxySettings.secretKey(AgentProxySettings.relayTokenName(lease: AgentProxySettings.adminLease)),
                                              AgentProxySettings.secretKey(AgentProxySettings.adminNimbusKeyName)]

    /// The owner's personal GitHub token for the admin container: in the
    /// data-protection keychain or nowhere, so never through `make`'s
    /// store, which falls back to the login keychain.
    static func personalGitHubToken() -> PersonalGitHubTokenStore {
        PersonalGitHubTokenStore {
            let (store, why) = KeychainSecrets.dataProtection(service: MacPlaces.serverService, bundleID: MacPlaces.own)
            return (store, why)
        }
    }

    /// The owner's OpenRouter key for the Sessions container: kept as the
    /// personal GitHub token is.
    static func openRouterKey() -> OpenRouterKeyStore {
        OpenRouterKeyStore {
            let (store, why) = KeychainSecrets.dataProtection(service: MacPlaces.serverService, bundleID: MacPlaces.own)
            return (store, why)
        }
    }

    /// The server's secrets, the app key protected where it can be.
    static func make() -> any SecretStore {
        let service = MacPlaces.serverService
        let (store, why) = KeychainSecrets.dataProtection(service: service, bundleID: MacPlaces.own)
        // Read once the platform is given: the first lookup comes after.
        // A protected item under another group the app reaches is moved
        // to its own group, never made again beside it.
        let elsewhere: [any SecretStore] = store == nil ? [] : [KeychainSecrets.anyGroup(service: service)]
        return ProtectedSecrets(legacy: KeychainSecrets(service: service), protected: store, elsewhere: elsewhere,
                                names: protectedNames, unprotected: why, log: { ServerPlatform.current.log("secrets: " + $0) })
    }
}

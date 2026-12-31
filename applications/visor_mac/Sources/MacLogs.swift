// Visor's logs on this Mac, for `visor_logs` (ServerLogs): the server's,
// agent-proxy's, the egress log and the relauncher's among Visor's logs, and
// each container's boot and processes' logs in its folder. With them, what a
// log has to be cleared of that the server's own store doesn't give: whatever
// is in the data-protection keychain under the server's service (the owner's
// GitHub token and OpenRouter key among them), and the client's passwords and
// SSH key, as the client runs in the same process.

import DiskVolumes
import Foundation
import VisorAgentProxyHost
import VisorContainerCore
import VisorServer
import VisorServerApple

enum MacLogs {
    static let logs = ServerLogs(logs: { all() },
                                 keptNames: { KeychainSecrets(service: MacPlaces.serverService).accounts() },
                                 otherSecrets: { otherSecrets() })

    private static func all() -> [ServerLogs.Log] {
        func own(_ name: String, _ file: String, before: String? = nil) -> ServerLogs.Log {
            ServerLogs.Log(name: name, files: [before ?? file + ".1", file].map { URL(fileURLWithPath: MacPlaces.log($0)) })
        }
        var logs = [own("server", "Visor-server.log"), own("agent-proxy", "Visor-agent-proxy.log"),
                    own("egress", "Visor-egress.log", before: "Visor-egress.1.log"), own("relaunch", "visor-relaunch.log")]
        let volumes = DiskVolumes.locate(dataDirectory: MacPlaces.folders.data)
        for (name, container) in [("sessions", ContainerLayout.sessions), ("admin", ContainerLayout.admin)] {
            guard let layout = try? ContainerLayout.locate(volumes, container: container) else { continue }
            logs.append(ServerLogs.Log(name: name + "/boot", files: [layout.bootLog]))
            let files = (try? FileManager.default.contentsOfDirectory(at: layout.logs, includingPropertiesForKeys: nil)) ?? []
            logs += files.filter { $0.pathExtension == "log" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
                .map { ServerLogs.Log(name: name + "/" + $0.deletingPathExtension().lastPathComponent, files: [$0]) }
        }
        return logs
    }

    private static func otherSecrets() -> [String: SecretLookup] {
        var found: [String: SecretLookup] = [:]
        if let store = KeychainSecrets.dataProtection(service: MacPlaces.serverService, bundleID: MacPlaces.own).store {
            // By name too: a keychain that won't list them says so of each.
            for name in Set(store.accounts() + [PersonalGitHubTokenStore.secret, OpenRouterKeyStore.secret]) { found[name] = store.lookup(name) }
        }
        if let store = KeychainSecrets.dataProtection(service: MacPlaces.clientService, bundleID: MacPlaces.own, thisDeviceOnly: false).store {
            for name in store.accounts() where name.hasPrefix("password.") || name == "ssh.key" { found["client " + name] = store.lookup(name) }
        }
        return found
    }
}

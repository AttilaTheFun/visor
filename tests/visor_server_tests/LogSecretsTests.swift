// A log is cleared of every secret Visor keeps (LogSecrets), and the list of
// them is the code's: each place in the code that keeps or reads one is known
// here, so a new one fails until it is taken out of the logs too.

import Foundation
import Testing
import VisorAgentProxy
import VisorProtocol
@testable import VisorServer

@Suite struct LogSecretsTests {
    /// Each file that keeps or reads a secret, with what it names it by. A
    /// new one: put its name in LogSecrets (or, for one kept apart from the
    /// server's store, in MacLogs' `otherSecrets`), then here.
    private static let known: [String: Set<String>] = [
        "AdminToken.swift": ["Self.secretKey", "Self.tokenKey"], "AgentProxyCommand.swift": ["key"], "AgentProxyEntryTokens.swift": ["key", "AgentProxySettings.secretKey"],
        "AgentProxyHost.swift": ["AgentProxySettings.secretKey"], "AppKeyKeeper.swift": ["Self.name"],
        "ContainerImageKeys.swift": ["ContainerSettings.imageKeyName", "name"], "KeptSecret.swift": ["key"], "LogSecrets.swift": ["name"],
        "MCPEndpoint.swift": ["secretKeys[header.name]"], "MacAdminTokenCommand.swift": ["VisorServer.adminTokenSecret"],
        "MacAgentProxy.swift": ["VisorServer.adminTokenSecret"], "MacClientSettings.swift": ["key"], "MacLogs.swift": ["name"],
        "MacServer.swift": ["\"password\""], "OpenRouterKey.swift": ["Self.secret"], "PersonalGitHubTokenStore.swift": ["Self.secret"],
        "ProtectedSecrets.swift": ["key"], "ProxySecretStore.swift": ["account"], "RunnerTokens.swift": ["Self.key"],
        "ServerCommand+Running.swift": ["\"password\""], "ServerCommand+Settings.swift": ["\"password\""], "SigningKeys.swift": ["Self.secretKey"],
        "VisorServer+Access.swift": ["\"password\""], "VisorServer+AdminPlacements.swift": ["AgentProxySettings.secretKey"],
        "VisorServer+AgentProxyEntries.swift": ["AgentProxySettings.secretKey"], "VisorServer+Controls.swift": ["\"tlsPassword\""],
        "VisorServer+EntryCheck.swift": ["AgentProxySettings.secretKey"], "VisorServer+MCPProxy.swift": ["MCPEndpoint.secretKey", "key"],
        "VisorServer+NativeMCPEntries.swift": ["key"], "VisorServer+PassThroughToken.swift": ["AgentProxySettings.secretKey", "MCPEndpoint.secretKey"],
        "VisorServer+Push.swift": ["\"apns.key\"", "\"apns.keyID\"", "\"apns.teamID\""], "VisorServer+PushProxy.swift": ["Self.pushProxyTokenKey"],
        "VisorServer+Reaching.swift": ["\"tlsPassword\""], "VisorServer+SettingsTool.swift": ["AgentProxySettings.secretKey"],
        "VisorServer+StartProxy.swift": ["MCPEndpoint.secretKey", "Self.pushProxyTokenKey"], "VisorServer+ToolServers.swift": ["AgentProxySettings.secretKey"],
        "VisorServer.swift": ["\"password\"", "key", "retiredGitHubProxyTokenKey", "retiredRunnerAgentTokensKey"],
    ]

    @Test func everyPlaceThatKeepsASecretIsKnown() throws {
        let environment = ProcessInfo.processInfo.environment
        let root = try #require(environment["RUNFILES_DIR"] ?? environment["TEST_SRCDIR"])
        var found: [String: Set<String>] = [:], settings = "", minting: Set<String> = []
        for path in try #require(environment["VISOR_SOURCES"]).split(separator: " ") {
            let file = URL(fileURLWithPath: root + "/" + path), text = try String(contentsOf: file, encoding: .utf8)
            if file.lastPathComponent == "AgentProxySettings.swift" { settings = text }
            if text.contains(/let token = (?:UUID|SecretToken)/) { minting.insert(file.lastPathComponent) }
            for match in text.matches(of: /(?:secrets|store|Secrets\(service: MacPlaces\.serverService\))\??\.(?:get|set|lookup)\(([A-Za-z."\[\]]+)/) {
                found[file.lastPathComponent, default: []].insert(String(match.1))
            }
        }
        #expect(found.count > 30)
        // The tokens the server makes and keeps in memory alone (`secretsInUse`).
        #expect(minting == ["VisorServer+Access.swift", "VisorServer+Migration.swift", "VisorServer+SessionArchive.swift", "AdminToken.swift"], "\(minting)")
        for (file, names) in found { #expect(names.subtracting(Self.known[file] ?? []).isEmpty, "\(file) keeps or reads a secret the logs aren't cleared of yet") }
        // And agent-proxy's own names, each beside the others.
        let named = settings.matches(of: /static let [A-Za-z]*Name = "([^"]+)"/).map { AgentProxySettings.secretKey(String($0.1)) }
        #expect(named.count >= 7)
        for name in named { #expect(LogSecrets.names.contains(name), "\(name)") }
        for scope in [AgentProxyCA.Scope.github, .anthropic, .entries] { #expect(LogSecrets.names.contains(scope.keyAccount)) }
    }

    private final class Store: SecretStore {
        let kept: [String: SecretLookup]

        init(_ kept: [String: SecretLookup]) { self.kept = kept }
        func get(_ key: String) -> String? {
            guard case .found(let value)? = kept[key] else { return nil }
            return value
        }
        func set(_ key: String, _ value: String?) {}
        func lookup(_ key: String) -> SecretLookup { kept[key] ?? .absent }
    }

    private static let settings: ServerSettings = {
        var settings = ServerSettings()
        settings.mcpEndpoints = [MCPEndpoint(name: "end", url: "https://end.example", headers: [.init(name: "X-Key", secret: true)])]
        settings.agentProxy = AgentProxySettings(mcp: .init(upstreams: [.init(name: "up", url: "https://up.example", secretHeaders: ["X-Up"])]))
        settings.agentProxy?.entries = [.init(name: "one", url: "https://one.example", auth: .init(header: "K", token: "entries/one"))]
        settings.container = ContainerSettings()
        settings.container?.image = ContainerImageSetting(address: "registry.example/a/b@sha256:" + String(repeating: "0", count: 64))
        return settings
    }()

    @Test func everyNameIsReadAndItsValueTakenOut() throws {
        let names = Set(LogSecrets.names + LogSecrets.names(in: Self.settings) + ["left by an older build"])
        for name in ["mcpHeader end x-key", "agent-proxy/mcp/up/x-up", "agent-proxy/entries/one", "container-image-key/registry.example", "password", "app-key"] {
            #expect(names.contains(name), "\(name)")
        }
        var kept: [String: SecretLookup] = [:], secrets: [String] = []
        for (index, name) in names.sorted().enumerated() {
            let secret = "made up secret number \(index)."
            secrets.append(secret)
            kept[name] = .found(secret)
        }
        let logs = ServerLogs(logs: { [] }, keptNames: { ["left by an older build"] }, otherSecrets: { ["apart": .found("a secret kept apart")] })
        let filter = LogFilter(secrets: try LogSecrets.values(settings: Self.settings, store: Store(kept), logs: logs))
        for secret in secrets + ["a secret kept apart"] { #expect(filter.cleared("so \(secret) it is".utf8) == "so [taken out] it is") }
        // One that can't be read: no log.
        for name in names {
            var some = kept
            some[name] = .unreadable("locked")
            #expect(throws: LogSecrets.Unreadable(name: name, why: "locked")) { try LogSecrets.values(settings: Self.settings, store: Store(some), logs: logs) }
        }
        #expect(throws: LogSecrets.Unreadable(name: "apart", why: "locked")) {
            try LogSecrets.values(settings: Self.settings, store: Store(kept), logs: ServerLogs(logs: { [] }, otherSecrets: { ["apart": .unreadable("locked")] }))
        }
    }
}

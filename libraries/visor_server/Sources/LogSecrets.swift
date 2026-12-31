// The secrets Visor keeps, by name, for a log to be cleared of
// (LogFilter): every name the code keeps one under, those its settings name,
// and whatever else the store says it has. A secret kept under a new name
// goes in here: LogSecretsTests looks for it in the code and fails without.

import Foundation
import VisorProtocol

enum LogSecrets {
    /// One couldn't be read, so no log can be cleared of it.
    struct Unreadable: Error, Equatable {
        let name: String
        let why: String
    }

    /// Kept under one name each, those no longer used too.
    static let names: [String] = [
        "password", AppKeyKeeper.name, AdminToken.secretKey, AdminToken.tokenKey, RunnerTokens.key, SigningKeys.secretKey, "tlsPassword",
        "apns.key", "apns.keyID", "apns.teamID", VisorServer.pushProxyTokenKey, VisorServer.retiredGitHubProxyTokenKey,
        VisorServer.retiredRunnerAgentTokensKey,
    ] + VisorServer.retiredHostAgentTokensKeys + ([
        AgentProxySettings.githubTokenName, AgentProxySettings.githubAppKeyName, AgentProxySettings.githubAppIDName,
        AgentProxySettings.githubAppInstallationName, AgentProxySettings.mcpTokenName, AgentProxySettings.adminNimbusKeyName,
        // The authorities' keys (AgentProxyCA.Scope).
        "ca-key.pem", "anthropic-ca-key.pem", "entries-ca-key.pem",
        // What agent-proxy kept until 0.109.
        "claude/oauth-token", "claude/accounts",
    ] + AgentProxySettings.relayLeases.map(AgentProxySettings.relayTokenName(lease:))).map(AgentProxySettings.secretKey)

    /// Kept under a name the settings give.
    static func names(in settings: ServerSettings) -> [String] {
        var names: [String] = []
        for endpoint in settings.mcpEndpoints {
            for header in endpoint.headers where header.secret {
                names.append(endpoint.secretKeys[header.name] ?? MCPEndpoint.secretKey(endpoint: endpoint.name, header: header.name))
            }
        }
        if let proxy = settings.agentProxy {
            names += proxy.entries.compactMap { $0.auth.map { AgentProxySettings.secretKey($0.token) } }
            for upstream in proxy.mcp?.upstreams ?? [] {
                names += upstream.secretHeaders.map { AgentProxySettings.secretKey(AgentProxySettings.mcpSecretName(upstream: upstream.name, header: $0)) }
            }
        }
        for image in [settings.container?.image, settings.adminContainer?.image].compactMap({ $0 }) {
            if let address = ContainerImageAddress(image.address) { names.append(ContainerSettings.imageKeyName(registry: address.registry)) }
        }
        return names
    }

    /// Every secret kept now, and those `inUse` (the server's `secretsInUse`),
    /// by value; refused when one can't be read.
    static func values(settings: ServerSettings, store: any SecretStore, logs: ServerLogs, inUse: [String] = []) throws(Unreadable) -> [String] {
        var values = inUse.filter { !$0.isEmpty }
        func take(_ name: String, _ found: SecretLookup) throws(Unreadable) {
            switch found {
            case .found(let value): if !value.isEmpty { values.append(value) }
            case .absent: break
            case .unreadable(let why): throw Unreadable(name: name, why: why)
            }
        }
        for name in Set(names + names(in: settings) + logs.keptNames()).sorted() { try take(name, store.lookup(name)) }
        for (name, found) in logs.otherSecrets().sorted(by: { $0.key < $1.key }) { try take(name, found) }
        // A header's plain value that looks like a secret all the same.
        for entry in settings.agentProxy?.entries ?? [] { values += entry.headers.values.filter { LogFilter.isDoubtful($0) } }
        return values
    }
}

extension VisorServer {
    /// The secrets this server holds in memory, kept nowhere: the tokens
    /// clients are signed in with, whose form is a UUID's, as an id's; those
    /// of the moves, exports and imports under way; its own runners'; and the
    /// password, app key and front's token it goes by now. An agent's token is
    /// a JWT, known by its shape.
    var secretsInUse: [String] {
        var secrets = tokens + adminHelloTokens + ownerHelloTokens + migrationsOut.keys + migrationsIn.keys + importsIn.keys
        secrets += runnerTokens.ownTokens + pushDevices.map(\.token) + [password, appKey ?? ""]
        if case .token(_, let value)? = front?.trust { secrets.append(value) }
        return secrets
    }
}

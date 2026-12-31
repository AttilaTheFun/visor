// visor_settings, for a session that may administer Visor
// (VisorServer+Administering): the settings shown, a secret, an address or a
// file only as set or not; and two of them set, whether clients keep
// messages and Super Compact's models and sizes. The rest is the owner's.

import Foundation
import VisorProtocol

extension VisorServer {
    private static let settingsOwner = "Everything else is the owner's to set, in Visor's Settings."

    func answerVisorSettings(fields: [String: JSONValue], asker: SessionRecord) -> (ok: Bool, text: String) {
        switch fields["action"]?.string {
        case "show": return (true, shownSettings)
        case "set":
            let answer = setSettings(fields)
            auditTool("visor_settings set", answer, by: asker)
            return answer
        default: return (false, "visor_settings' `action` is show or set.")
        }
    }

    private var shownSettings: String {
        func on(_ value: Bool) -> String { value ? "on" : "off" }
        func isSet(_ value: String?) -> String { (value ?? "").isEmpty ? "not set" : "set" }
        func kept(_ name: String) -> String {
            switch Self.secrets.lookup(AgentProxySettings.secretKey(name)) {
            case .found(let value): isSet(value)
            case .absent: "not set"
            case .unreadable: "can't be read now"
            }
        }
        let compact = settings.superCompact ?? SuperCompactSettings()
        let github = kept(AgentProxySettings.githubAppKeyName) == "set" ? "set" : kept(AgentProxySettings.githubTokenName)
        var lines = [
            "Clients keep messages: \(on(settings.clientsKeepMessages))",
            "Super Compact: map \(compact.mapModel), merge \(compact.mergeModel), final \(compact.finalModel), "
                + "\(compact.chunkTokens) tokens a chunk, \(compact.mergeGroup) parts a merge",
            "Reached from: the local network \(on(settings.lan)), a VPN \(on(settings.vpn)), SSH \(on(settings.sshEnabled))",
            "Sign-in asked: \(settings.asksNothing ? "none" : "password"); password: \(isSet(password))",
            "TLS certificate: \(isSet(settings.tlsIdentityPath))",
            "Proxy or tunnel: \(on(settings.proxyEnabled)); its address: \(isSet(settings.publicAddress))",
            "Standalone: \(on(settings.standalone))",
            "Push proxy: \(isSet(settings.pushProxy))",
            "Runners must show a token: \(on(settings.runnerTokensRequired))",
            "GitHub credential: \(github); Nimbus admin key: \(kept(AgentProxySettings.adminNimbusKeyName))",
            "Tool servers: \(settings.agentProxy?.entries.count ?? 0) (tool_servers lists them)",
        ]
        for (title, container) in [("Sessions container", settings.container), ("Admin container", settings.adminContainer)] {
            guard let container else {
                lines.append("\(title): off")
                continue
            }
            lines.append("\(title): " + ([on(container.enabled)] + [
                container.cpus.map { "\($0) CPUs" }, container.memoryGiB.map { "\($0) GB memory" }, "\(container.resolvedDiskGiB) GB disk",
                container.sessionMemoryGiB.map { "\($0) GB a session" }, "idle stop after \(container.idleMinutes) min",
                "Rosetta \(on(container.rosetta))", "read-only disks \(container.disks.count)",
                container.image == nil && container.imageDigest == nil ? nil : "an image of its own",
            ].compactMap { $0 }).joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    private func setSettings(_ fields: [String: JSONValue]) -> (ok: Bool, text: String) {
        var next = settings, done: [String] = []
        if let given = fields["clientsKeepMessages"], !given.isNull {
            guard let keep = given.bool else { return (false, "`clients_keep_messages` is true or false.") }
            next.clientsKeepMessages = keep
            done.append("clients \(keep ? "keep" : "don't keep") messages on their disk")
        }
        if let given = fields["superCompact"], !given.isNull {
            guard let object = given.object, !object.isEmpty else { return (false, "`super_compact` is an object of its models and sizes.") }
            var compact = settings.superCompact ?? SuperCompactSettings()
            for (key, value) in object.sorted(by: { $0.key < $1.key }) {
                switch key {
                case "map_model", "merge_model", "final_model":
                    guard let model = value.string, claudeTakes(model) else {
                        return (false, "`\(key)` is haiku, sonnet, opus or a Claude model's id as this computer lists it.")
                    }
                    if key == "map_model" { compact.mapModel = model } else if key == "merge_model" { compact.mergeModel = model } else { compact.finalModel = model }
                case "chunk_tokens":
                    guard let size = value.int, (10_000...150_000).contains(size) else { return (false, "`chunk_tokens` is 10000 to 150000.") }
                    compact.chunkTokens = size
                case "merge_group":
                    guard let size = value.int, (2...20).contains(size) else { return (false, "`merge_group` is 2 to 20.") }
                    compact.mergeGroup = size
                default: return (false, "\(key) isn't one of Super Compact's settings.")
                }
                done.append("Super Compact's \(key) is \(value.string ?? value.int.map(String.init) ?? "")")
            }
            next.superCompact = compact
        }
        guard !done.isEmpty else { return (false, "This sets `clients_keep_messages` and `super_compact` alone. \(Self.settingsOwner)") }
        settings = next
        if done.contains(where: { $0.hasPrefix("clients") }) { broadcastSessions() }
        return (true, "Set: " + done.joined(separator: "; ") + ".")
    }

    private func claudeTakes(_ model: String) -> Bool {
        ["haiku", "sonnet", "opus"].contains(model) || catalogs().first { $0.agent == .claude }?.models.contains { $0.id == model } == true
    }
}

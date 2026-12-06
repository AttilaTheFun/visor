// How the server is reached, as set: its network paths — this computer
// itself (always), the LAN, a VPN, the computer's own SSH, and a reverse
// proxy or tunnel of your own at an address you set — each on or off,
// apart from what a client must show (`authentication`); and TLS. Kept
// in the data directory with the sessions.

import Foundation
import VisorProtocol

public struct ServerSettings: Codable, Equatable, Sendable {
    /// Let the LAN reach the port: the home or office network this
    /// computer is on.
    public var lan = false
    /// Let a VPN reach the port: a tailnet, a company's VPN (the
    /// interfaces such networks make; `NetworkAddress.Kind`).
    public var vpn = false
    /// Whether the network reaches the port at all: the listener is on
    /// every interface then, and each connection is let in or not by the
    /// path it came on.
    public var reachableFromNetwork: Bool { lan || vpn }
    /// Also listen on a socket file only this user can open
    /// (`VisorServer.socketPath`): a client that comes through the
    /// computer's own SSH as this user reaches it there, already
    /// authenticated, and needs no password. Off, SSH clients reach the
    /// port on loopback instead, with the password.
    public var sshEnabled = true
    /// A PKCS#12 file with the certificate and key to serve TLS with;
    /// empty for plain TCP (TLS being the front's, or the path trusted).
    /// Its password is a secret (`tlsPassword`).
    public var tlsIdentityPath = ""
    /// A reverse proxy or a tunnel of your own in front of the server
    /// (on this computer, or wherever its address leads): on, clients are
    /// told `publicAddress`, the URL it gives, first.
    public var proxyEnabled = false
    /// The proxy's or tunnel's URL (`https://proxy.example.com/visor`), or
    /// a name on the network with certificates (HTTPS at the root).
    public var publicAddress = ""
    /// The paths a front on the computer it runs in reaches it at — that
    /// computer's loopback, its LAN, its VPN (`http://192.168.1.20:7440`)
    /// — for a server in a container, behind Visor Runner: given to clients
    /// in place of the server's own interfaces' addresses, which only that
    /// computer reaches. Empty for a server on a computer of its own.
    public var frontPaths: [String] = []
    /// This server's id on the network of computers: made once, kept.
    public var serverID = ""
    /// What a client must show: "password" (a bearer that is the
    /// password, or a token hello gave), or "none" — anyone who reaches
    /// the server is let in, the path being the proof (a LAN or a VPN of
    /// one's own, SSH alone, a front of your own that signs users in).
    public var authentication = "password"
    /// The server stands alone: reached only at the address each client
    /// added it at (a front it sits behind: an authenticating proxy), its
    /// own addresses, its SSH key and the computers it knows told to no
    /// one, introductions refused. Also on with VISOR_STANDALONE=1.
    public var standalone = false
    /// Let clients keep the sessions' messages on their disk, so a thread
    /// opens as last seen, syncs only what changed and reads back offline.
    /// Off, they keep only the pages they show, in memory, and ask this
    /// server again for any they let go of (`Envelope.keepMessages`).
    public var clientsKeepMessages = true
    /// Each session's agent runs under a host of its own (visor-agent-host),
    /// apart from the server: a restart or an update leaves it working, and
    /// one that runs away cannot take the server down. Off, agents are the
    /// server's own children. On unless turned off; VISOR_DETACH_AGENT_HOST
    /// (0 or 1) overrides it (VisorServer.detachesAgents).
    public var detachAgents = true
    /// A native session's agent runs under agent_protocol's agent-wrapper,
    /// which dials the server's driver as a container's does (the session
    /// driven: VisorServer+NativeDialIn), rather than under visor-agent-host
    /// with the server's own adapters. On unless turned off (from 0.75:
    /// every session runs through a wrapper; the host path is removed in
    /// the release after); taken at each agent's start, so a running agent
    /// keeps its path until its next. VISOR_NATIVE_AGENTS_DIAL_IN (0 or 1)
    /// overrides it (VisorServer.nativeAgentsDialIn).
    public var nativeAgentsDialIn = true
    /// The MCP servers passed on to the sessions' agents (MCPProxy): each a
    /// name, an address and headers, a secret one's value kept with the
    /// server's secrets (MCPEndpoint.secretKey).
    public var mcpEndpoints: [MCPEndpoint] = []
    /// Where pushes go when this computer has no APNs key of its own: a
    /// proxy that holds the key and signs them, at
    /// `<pushProxy>/apns/…`. Empty for none. Its
    /// token for this server is a secret (`VisorServer.pushProxyTokenKey`).
    public var pushProxy = ""
    /// Whether agent_protocol's Claim must show its runner's token
    /// (RunnerTokens; `PUT /api/runners/tokens {required}`). Off until the
    /// runners that claim here send one: off, a claim with none is let in
    /// (and logged once per runner); a wrong one is refused either way.
    // TODO(2026-11-16): switch `runnerTokensRequired` on as soon as
    // Shireworks' runner (shireworks#452) sends runner tokens. Until then,
    // anything reaching the gRPC port can claim a waiting job and read its
    // session's transcript and MCP.
    public var runnerTokensRequired = false
    /// Visor's agent-proxy (AgentProxySettings, docs/agent-proxy.md): the
    /// native sessions' MCP pass-through and the containers' egress, GitHub
    /// gate and DNS. None, the default: no agent-proxy runs.
    public var agentProxy: AgentProxySettings?
    /// Super Compact's models and sizes (SuperCompactSettings,
    /// docs/super-compact.md). None, the default: Haiku, Sonnet and Opus,
    /// in chunks of about 120,000 tokens.
    public var superCompact: SuperCompactSettings?
    /// The Sessions container's (ContainerSettings, docs/containers.md):
    /// whether it's on, its CPUs, memory and idle stop, and an image digest
    /// in place of the release's. None, the default: off.
    /// Kept as `containers.default` (read from `container` in a file from
    /// before the admin container).
    public var container: ContainerSettings?
    /// The admin container's (docs/containers.md, "The admin container"):
    /// its own switch, CPUs, memory and idle stop; its image and checkouts'
    /// folder the Sessions container's unless it names its own. Kept as
    /// `containers.admin`. None, the default: off.
    public var adminContainer: ContainerSettings?

    public init() {}

    /// The containers' settings as the file keeps them.
    struct Containers: Codable {
        var `default`: ContainerSettings?
        var admin: ContainerSettings?

        enum CodingKeys: String, CodingKey { case `default`, admin }

        init(default: ContainerSettings?, admin: ContainerSettings?) {
            self.default = `default`
            self.admin = admin
        }

        // Each read on its own: one that can't be read is none.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.default = (try? c.decodeIfPresent(ContainerSettings.self, forKey: .default)) ?? nil
            admin = (try? c.decodeIfPresent(ContainerSettings.self, forKey: .admin)) ?? nil
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(self.default, forKey: .default)
            try c.encodeIfPresent(admin, forKey: .admin)
        }
    }

    enum CodingKeys: String, CodingKey {
        case lan, vpn, reachableFromNetwork, sshEnabled, tlsIdentityPath, proxyEnabled, publicAddress, serverID, authentication, standalone,
             frontPaths, clientsKeepMessages, detachAgents, nativeAgentsDialIn, mcpEndpoints, pushProxy, runnerTokensRequired, agentProxy, superCompact, container,
             containers
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lan, forKey: .lan)
        try c.encode(vpn, forKey: .vpn)
        try c.encode(sshEnabled, forKey: .sshEnabled)
        try c.encode(tlsIdentityPath, forKey: .tlsIdentityPath)
        try c.encode(proxyEnabled, forKey: .proxyEnabled)
        try c.encode(publicAddress, forKey: .publicAddress)
        try c.encode(serverID, forKey: .serverID)
        try c.encode(authentication, forKey: .authentication)
        try c.encode(standalone, forKey: .standalone)
        if !frontPaths.isEmpty { try c.encode(frontPaths, forKey: .frontPaths) }
        try c.encode(clientsKeepMessages, forKey: .clientsKeepMessages)
        try c.encode(detachAgents, forKey: .detachAgents)
        // Kept only when turned off: a file that doesn't say is on.
        if !nativeAgentsDialIn { try c.encode(nativeAgentsDialIn, forKey: .nativeAgentsDialIn) }
        if !mcpEndpoints.isEmpty { try c.encode(mcpEndpoints, forKey: .mcpEndpoints) }
        if !pushProxy.isEmpty { try c.encode(pushProxy, forKey: .pushProxy) }
        if runnerTokensRequired { try c.encode(runnerTokensRequired, forKey: .runnerTokensRequired) }
        try c.encodeIfPresent(agentProxy, forKey: .agentProxy)
        try c.encodeIfPresent(superCompact, forKey: .superCompact)
        if container != nil || adminContainer != nil {
            try c.encode(Containers(default: container, admin: adminContainer), forKey: .containers)
        }
        // The default's under the old key too, for a release or two: a
        // server rolled back to 0.78 or before reads `container` alone, and
        // without it would take the Sessions container for off (its placed
        // sessions not started).
        try c.encodeIfPresent(container, forKey: .container)
    }

    public static func kept(at url: URL) -> ServerSettings {
        guard let data = try? Data(contentsOf: url), let settings = try? JSONDecoder().decode(ServerSettings.self, from: data) else { return ServerSettings() }
        return settings
    }

    // Decoded field by field: a file from before a field reads as the
    // default, not as unreadable. One from before 0.50 may still have the
    // containers' settings (containerImage, containerHost, containerCallback,
    // containerSignIn, containerSignInUser): passed over, as any key not
    // read here is.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A file from before the paths: "reachable from the network" was
        // the LAN and a VPN both; an address set was a proxy in use.
        let network = try c.decodeIfPresent(Bool.self, forKey: .reachableFromNetwork) ?? false
        lan = try c.decodeIfPresent(Bool.self, forKey: .lan) ?? network
        vpn = try c.decodeIfPresent(Bool.self, forKey: .vpn) ?? network
        sshEnabled = try c.decodeIfPresent(Bool.self, forKey: .sshEnabled) ?? true
        tlsIdentityPath = try c.decodeIfPresent(String.self, forKey: .tlsIdentityPath) ?? ""
        publicAddress = try c.decodeIfPresent(String.self, forKey: .publicAddress) ?? ""
        proxyEnabled = try c.decodeIfPresent(Bool.self, forKey: .proxyEnabled) ?? !publicAddress.isEmpty
        standalone = try c.decodeIfPresent(Bool.self, forKey: .standalone) ?? false
        frontPaths = try c.decodeIfPresent([String].self, forKey: .frontPaths) ?? []
        clientsKeepMessages = try c.decodeIfPresent(Bool.self, forKey: .clientsKeepMessages) ?? true
        serverID = try c.decodeIfPresent(String.self, forKey: .serverID) ?? ""
        authentication = try c.decodeIfPresent(String.self, forKey: .authentication) ?? "password"
        detachAgents = try c.decodeIfPresent(Bool.self, forKey: .detachAgents) ?? true
        nativeAgentsDialIn = try c.decodeIfPresent(Bool.self, forKey: .nativeAgentsDialIn) ?? true
        mcpEndpoints = try c.decodeIfPresent([MCPEndpoint].self, forKey: .mcpEndpoints) ?? []
        pushProxy = try c.decodeIfPresent(String.self, forKey: .pushProxy) ?? ""
        runnerTokensRequired = try c.decodeIfPresent(Bool.self, forKey: .runnerTokensRequired) ?? false
        // One that can't be read leaves the rest of the settings as they are
        // (agent-proxy itself keeps the last it started with: its host).
        agentProxy = (try? c.decodeIfPresent(AgentProxySettings.self, forKey: .agentProxy)) ?? nil
        superCompact = (try? c.decodeIfPresent(SuperCompactSettings.self, forKey: .superCompact)) ?? nil
        // `containers` from 0.79; `container` alone before, the default's.
        let containers = (try? c.decodeIfPresent(Containers.self, forKey: .containers)) ?? nil
        container = containers?.default ?? ((try? c.decodeIfPresent(ContainerSettings.self, forKey: .container)) ?? nil)
        adminContainer = containers?.admin
    }

    public func keep(at url: URL) {
        if let data = try? JSONEncoder().encode(self) { try? data.write(to: url, options: .atomic) }
    }

    /// Whether anyone who reaches the server is let in.
    public var asksNothing: Bool { authentication == "none" }
}

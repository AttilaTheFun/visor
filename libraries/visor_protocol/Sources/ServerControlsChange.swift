/// What a client changes of a server's own settings (`PUT /api/settings`):
/// each field set is changed, the rest left as they are. Its owner's
/// Settings sends one field at a time, as each is edited.
public struct ServerControlsChange: Equatable, Sendable {
    /// A new password (never empty: one can't be taken away).
    public var password: String?
    public var authentication: String?
    public var lan: Bool?
    public var vpn: Bool?
    public var sshEnabled: Bool?
    public var proxyEnabled: Bool?
    public var publicAddress: String?
    public var tlsIdentityPath: String?
    /// The TLS identity's password, kept with the secrets: the server
    /// listens again with it.
    public var tlsPassword: String?
    /// Taken by no server any more (agents always run apart from it): kept
    /// for clients that still send it, until the release after.
    public var detachAgents: Bool?
    public var clientsKeepMessages: Bool?
    /// The Sessions container on or off (ContainerSettings.enabled).
    public var containerEnabled: Bool?
    /// Its CPUs and memory cap in GiB (ContainerSettings.cpus, .memoryGiB):
    /// taken at its next start, never by restarting it. Within this
    /// computer's (docs/containers.md, Settings), or refused.
    public var containerCPUs: Amount?
    public var containerMemoryGiB: Amount?
    /// Its disk's size in GiB (ContainerSettings.diskGiB): at its next start,
    /// on a new, empty disk.
    public var containerDiskGiB: Amount?
    /// Whether programs made for Intel run in it (ContainerSettings.rosetta):
    /// at its next start.
    public var containerRosetta: Bool?
    /// Whether its agents may make boxes (ContainerSettings.boxes), and the
    /// folders those see: at once, but for more watchers of files, at its
    /// next start.
    public var containerBoxes: Bool?
    public var containerBoxesShown: [String]?
    /// The most memory each session in it may use, in GiB, 0 for no limit
    /// (ContainerSettings.sessionMemoryGiB): taken at once.
    public var containerSessionMemoryGiB: Amount?
    /// Its image (ContainerSettings.image), at its next start, on a new,
    /// empty disk; one with no address for the release's.
    public var containerImage: ContainerImageSetting?
    /// Minutes with nothing in it before it's stopped
    /// (ContainerSettings.idleMinutes): taken at once.
    public var containerIdleMinutes: Amount?
    /// The admin container's, as the Sessions container's above.
    public var adminContainerEnabled: Bool?
    public var adminContainerCPUs: Amount?
    public var adminContainerMemoryGiB: Amount?
    public var adminContainerDiskGiB: Amount?
    public var adminContainerRosetta: Bool?
    public var adminContainerImage: ContainerImageSetting?
    public var adminContainerSessionMemoryGiB: Amount?
    public var adminContainerIdleMinutes: Amount?
    /// The email its agents commit with; empty for the default.
    public var adminContainerGitEmail: String?

    /// A number of the container's, changed: set, or back to its default
    /// (`null` or `"default"` in JSON). Anything else (a word, a fraction)
    /// is kept as it came, for the server to refuse.
    public enum Amount: Equatable, Sendable {
        case to(Int)
        case byDefault
        case unreadable(JSONValue)
    }

    public init(password: String? = nil, authentication: String? = nil, lan: Bool? = nil, vpn: Bool? = nil, sshEnabled: Bool? = nil,
                proxyEnabled: Bool? = nil, publicAddress: String? = nil, tlsIdentityPath: String? = nil, tlsPassword: String? = nil,
                detachAgents: Bool? = nil, clientsKeepMessages: Bool? = nil, containerEnabled: Bool? = nil, containerCPUs: Amount? = nil,
                containerMemoryGiB: Amount? = nil, containerIdleMinutes: Amount? = nil) {
        self.password = password
        self.authentication = authentication
        self.lan = lan
        self.vpn = vpn
        self.sshEnabled = sshEnabled
        self.proxyEnabled = proxyEnabled
        self.publicAddress = publicAddress
        self.tlsIdentityPath = tlsIdentityPath
        self.tlsPassword = tlsPassword
        self.detachAgents = detachAgents
        self.clientsKeepMessages = clientsKeepMessages
        self.containerEnabled = containerEnabled
        self.containerCPUs = containerCPUs
        self.containerMemoryGiB = containerMemoryGiB
        self.containerIdleMinutes = containerIdleMinutes
    }

    /// A change of a container's disk alone.
    public static func disk(_ size: Amount, admin: Bool) -> ServerControlsChange {
        var change = ServerControlsChange()
        if admin { change.adminContainerDiskGiB = size } else { change.containerDiskGiB = size }
        return change
    }

    /// A change of a container's Rosetta alone.
    public static func rosetta(_ on: Bool, admin: Bool) -> ServerControlsChange {
        var change = ServerControlsChange()
        if admin { change.adminContainerRosetta = on } else { change.containerRosetta = on }
        return change
    }

    /// A change of the Sessions container's boxes alone.
    public static func boxes(_ on: Bool? = nil, shown: [String]? = nil) -> ServerControlsChange {
        var change = ServerControlsChange()
        change.containerBoxes = on
        change.containerBoxesShown = shown
        return change
    }

    /// A change of a container's sessions' memory alone.
    public static func sessionMemory(_ gib: Amount, admin: Bool) -> ServerControlsChange {
        var change = ServerControlsChange()
        if admin { change.adminContainerSessionMemoryGiB = gib } else { change.containerSessionMemoryGiB = gib }
        return change
    }

    /// A change of a container's image alone.
    public static func image(_ image: ContainerImageSetting, admin: Bool) -> ServerControlsChange {
        var change = ServerControlsChange()
        if admin { change.adminContainerImage = image } else { change.containerImage = image }
        return change
    }

    /// A change of the admin container's alone.
    public static func adminContainer(enabled: Bool? = nil, cpus: Amount? = nil, memoryGiB: Amount? = nil,
                                      idleMinutes: Amount? = nil, gitEmail: String? = nil) -> ServerControlsChange {
        var change = ServerControlsChange()
        change.adminContainerEnabled = enabled
        change.adminContainerCPUs = cpus
        change.adminContainerMemoryGiB = memoryGiB
        change.adminContainerIdleMinutes = idleMinutes
        change.adminContainerGitEmail = gitEmail
        return change
    }
}

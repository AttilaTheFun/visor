/// A server as its owner's menu and Settings show it (`GET /api/settings`):
/// how it is reached and signed in to, what it is doing, and the settings
/// those change (`PUT /api/settings`, ServerControlsChange). Visor on the
/// Mac reads its own server's this way, whichever process runs it.
public struct ServerControls: Equatable, Sendable {
    /// The settings a change sets (ServerSettings' own, as the server keeps
    /// them).
    public struct Settings: Equatable, Sendable {
        /// "password", or "none": what a client shows to sign in.
        public var authentication: String
        public var lan: Bool
        public var vpn: Bool
        /// SSH clients let in at the socket file without a password.
        public var sshEnabled: Bool
        public var proxyEnabled: Bool
        public var publicAddress: String
        public var tlsIdentityPath: String
        /// Always true from the server, which runs every agent apart from
        /// itself (under agent-wrapper): kept for clients that still show
        /// the switch, until the release after.
        public var detachAgents: Bool
        public var clientsKeepMessages: Bool
        /// The Sessions container's setting (ContainerSettings.enabled): on
        /// only where the Mac can run it, which Settings decides.
        public var containerEnabled: Bool
        /// Its image digest in place of the release's (`sha256:…`); empty
        /// for the release's. Set in the server's settings file.
        public var containerImageDigest: String
        /// Its image in place of the release's, with the registry's user
        /// name and authority (never its key).
        public var containerImage = ContainerImageSetting()
        /// Its CPUs and memory cap in GiB as set; nil for the defaults
        /// (`containerLimits` says what they are). Taken at its next start.
        public var containerCPUs: Int?
        public var containerMemoryGiB: Int?
        /// Its disk's size in GiB as set; nil for the default. Another one
        /// starts it on a new, empty disk.
        public var containerDiskGiB: Int?
        /// Whether programs made for Intel run in it, under Rosetta.
        public var containerRosetta = false
        /// The boxes its agents may make; nil: none.
        public var containerBoxes: ContainerBoxes?
        /// The most memory each session in it may use, in GiB, as set: nil
        /// for the default, 0 for no limit.
        public var containerSessionMemoryGiB: Int?
        /// Minutes with nothing in it before it's stopped.
        public var containerIdleMinutes: Int
        /// The read-only disks a person added to the Sessions container
        /// (ContainerReadOnlyDisk): each a disk image file on the Mac
        /// mounted read-only at its place. Empty: none, and from a server
        /// before 0.115.
        public var containerReadOnlyDisks: [ContainerReadOnlyDisk] = []
        /// The admin container's switch, CPUs, memory, idle minutes and
        /// image, as the Sessions container's are. Off, and the defaults,
        /// from a server before 0.79.
        public var adminContainerEnabled = false
        public var adminContainerCPUs: Int?
        public var adminContainerMemoryGiB: Int?
        public var adminContainerDiskGiB: Int?
        public var adminContainerRosetta = false
        public var adminContainerImage = ContainerImageSetting()
        public var adminContainerImageDigest = ""
        public var adminContainerSessionMemoryGiB: Int?
        public var adminContainerIdleMinutes = 30
        /// The email the admin container's agents commit with; empty for
        /// the GitHub account's noreply address.
        public var adminContainerGitEmail = ""

        public init(authentication: String = "password", lan: Bool = false, vpn: Bool = false, sshEnabled: Bool = true,
                    proxyEnabled: Bool = false, publicAddress: String = "", tlsIdentityPath: String = "", detachAgents: Bool = true,
                    clientsKeepMessages: Bool = true, containerEnabled: Bool = false, containerImageDigest: String = "",
                    containerCPUs: Int? = nil, containerMemoryGiB: Int? = nil, containerIdleMinutes: Int = 30) {
            self.authentication = authentication
            self.lan = lan
            self.vpn = vpn
            self.sshEnabled = sshEnabled
            self.proxyEnabled = proxyEnabled
            self.publicAddress = publicAddress
            self.tlsIdentityPath = tlsIdentityPath
            self.detachAgents = detachAgents
            self.clientsKeepMessages = clientsKeepMessages
            self.containerEnabled = containerEnabled
            self.containerImageDigest = containerImageDigest
            self.containerCPUs = containerCPUs
            self.containerMemoryGiB = containerMemoryGiB
            self.containerIdleMinutes = containerIdleMinutes
        }

        /// Anyone who reaches the server is let in.
        public var asksNothing: Bool { authentication == "none" }
    }

    /// What the Sessions container's CPUs, memory and idle minutes may be
    /// set to on this computer (docs/containers.md, Settings), and their
    /// defaults: a value outside them is refused, never clamped.
    public struct ContainerLimits: Equatable, Sendable {
        /// At least one CPU, at most this computer's cores; eight by
        /// default, leaving two of them.
        public var minimumCPUs: Int
        public var maximumCPUs: Int
        public var defaultCPUs: Int
        /// At least 4 GiB, at most all of this computer's less 4; by default
        /// half of what's free when it starts, within 4 and 24.
        public var minimumMemoryGiB: Int
        public var maximumMemoryGiB: Int
        public var defaultMemoryCapGiB: Int
        /// Its disk: the sizes a person picks from, and the least, the most
        /// and the default.
        public var minimumDiskGiB = 64
        public var maximumDiskGiB = 2048
        public var defaultDiskGiB = 64
        /// Each session's memory: the most a setting may be, and the
        /// default; nil from a server that holds sessions to none (before 0.112).
        public var maximumSessionMemoryGiB: Int?
        public var defaultSessionMemoryGiB: Int?
        public var minimumIdleMinutes: Int
        public var maximumIdleMinutes: Int
        public var defaultIdleMinutes: Int
        /// When a change takes effect, said for a person.
        public var note: String

        public init(minimumCPUs: Int = 1, maximumCPUs: Int, defaultCPUs: Int, minimumMemoryGiB: Int = 4, maximumMemoryGiB: Int,
                    defaultMemoryCapGiB: Int = 24, minimumIdleMinutes: Int = 1, maximumIdleMinutes: Int = 1440,
                    defaultIdleMinutes: Int = 30, note: String = "") {
            self.minimumCPUs = minimumCPUs
            self.maximumCPUs = maximumCPUs
            self.defaultCPUs = defaultCPUs
            self.minimumMemoryGiB = minimumMemoryGiB
            self.maximumMemoryGiB = maximumMemoryGiB
            self.defaultMemoryCapGiB = defaultMemoryCapGiB
            self.minimumIdleMinutes = minimumIdleMinutes
            self.maximumIdleMinutes = maximumIdleMinutes
            self.defaultIdleMinutes = defaultIdleMinutes
            self.note = note
        }

        /// Said for a person whose limit for each session (`gib`, 0 for none)
        /// can't be reached, their container having `memory` GiB: nil when
        /// it can.
        public static func unreachable(sessionMemoryGiB gib: Int, in memory: Int) -> String? {
            guard gib >= memory else { return nil }
            return "This container has \(memory) GiB, so this limit has no effect. Pick less than that to keep one session from using up the others' memory."
        }
    }

    /// The computer's name, the server's id and version.
    public var host = ""
    public var id = ""
    public var version = ""
    /// The port it serves on (7433).
    public var port = 7433
    /// What every client signs in with; empty until one is set.
    /// The owner alone is told it: "" for anyone else (`passwordSet`).
    public var password = ""
    /// Whether one is set, said to whoever isn't told it.
    public var passwordSet = false
    /// Whether it listens on its port.
    public var listening = false
    /// Why it couldn't, last time.
    public var lastError: String?
    /// An update that didn't stay up and was rolled back.
    public var updateNotice: String?
    /// The sessions whose turn a relaunch of the server would cut now, by
    /// title: mid-turn in one of the computer's containers (their VMs run
    /// in the server's process) or on the old host path. A native agent
    /// under agent-wrapper outlives a relaunch, and isn't among them. What
    /// an update waits for (Visor.app's VisorUpdates); empty from a server
    /// before 0.80.
    public var turnsAtRisk: [String] = []
    /// The sessions between turns whose agents have something running in the
    /// background that a relaunch would end, by title: in one of the
    /// computer's containers. An update waits for these too; empty from a
    /// server before 0.113.
    public var backgroundAtRisk: [String] = []
    /// Whether a password is kept but can't be read for now (a locked
    /// keychain): one is set all the same, and none is to be asked for.
    public var passwordUnreadable = false
    /// The address clients are told; nil when only this computer and SSH
    /// reach it.
    public var reachableAddress: String?
    /// Its connection codes, once it has a password and an address.
    public var codes: ConnectionCodes?
    /// The clients connected to its live channel.
    public var clientCount = 0
    /// Whether it serves TLS itself (the identity set is read).
    public var servesTLS = false
    /// `ssh://user@address` for each of this computer's addresses, while
    /// SSH clients are let in.
    public var sshPaths: [String] = []
    public var settings = Settings()
    /// Whether agents run apart from it as its environment sets it, which
    /// clients show as not theirs to change: always true from the server
    /// now (no setting is left), for clients that still show the switch,
    /// until the release after.
    public var detachingSet: Bool?
    /// The APNs key's ids, and whether all of it is set.
    public var apnsKeyID = ""
    public var apnsTeamID = ""
    public var apnsConfigured = false
    /// The devices that asked for notifications.
    public var pushDevices = 0
    /// Whether there is an admin token.
    public var hasAdminToken = false
    /// What the container's CPUs, memory and idle minutes may be set to
    /// here; nil from a server that doesn't say (before 0.73).
    public var containerLimits: ContainerLimits?

    public init() {}

    /// Whether it serves: a password set, or nothing asked.
    public var hasPassword: Bool { !password.isEmpty || passwordSet || settings.asksNothing || passwordUnreadable }
}

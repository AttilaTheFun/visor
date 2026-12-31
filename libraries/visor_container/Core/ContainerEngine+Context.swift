// What the container engine is given by the server that runs it: its name,
// this Mac,
// where the Visor volume is, Visor's Linux programs, the relay's
// socket and token, the driver link's socket and the driver's port, agent-proxy's
// authorities' certificates to trust, the backends, the settings as they are now, how many
// sessions are placed in the container, the clock and the log.

import DiskVolumes
import Foundation
import VisorProtocol

extension ContainerEngine {
    public struct Context: Sendable {
        /// Its name: the guest's hostname, Containerization's, the lease its
        /// relay's header names (`visor-sessions`, `visor-admin`), and its
        /// agents' runner.
        public var name: String
        public var host: ContainerHost
        /// The container's folder on the Visor volume (ContainerLayout.locate),
        /// or why there is none.
        public var locate: @Sendable () throws -> ContainerLayout
        /// The app's Contents/Resources/Linux; nil for a build without them.
        public var linuxPrograms: URL?
        /// Visor's version, naming the programs' folder on the volume.
        public var version: String
        /// The Sessions folder as the guest sees it, and as agents are told
        /// it (/Volumes/Sessions). Always given: what's made up in a test
        /// must never reach this computer's own.
        public var sessions: String
        /// The same folder on the host: the Sessions volume where volumes.json
        /// says it's mounted, or the Visor volume's `Sessions/` (VisorLayout);
        /// `sessions` itself unless given.
        public var sessionsOnHost: String
        /// The two together.
        public var sessionsShare: SharedFolder { SharedFolder(host: sessionsOnHost, guest: sessions) }
        /// The relay's socket on the host (under 104 bytes, in a folder of
        /// this user's alone).
        public var relaySocket: URL
        /// The relay's token as it is now (agent-proxy/relay-token).
        public var relayToken: @Sendable () -> String?
        /// The driver link's socket on the host (beside the relay's unless
        /// given: the same folder, this user's alone).
        public var driverSocket: URL
        /// Visor's driver (agent_protocol's AgentDriver) on this Mac's
        /// loopback: 7434, unless a test runs its own.
        public var driverPort: Int
        /// agent-proxy's authorities' certificates (public, never a key),
        /// as they are at each boot: GitHub's and Anthropic's, which the
        /// guest trusts (ContainerEngine+Trust). None: nothing trusted.
        public var authorities: @Sendable () -> [URL]
        public var assets: any ContainerAssetBackend
        /// How the registry of Settings' image is reached (its key, read
        /// when it's pulled); nil for a public one.
        public var imageAccess: @Sendable () throws -> ImageAccess? = { nil }
        /// This Mac's Rosetta, as it is at each boot.
        public var rosetta: @Sendable () -> RosettaAvailability = { .notSupported }
        /// The agents' programs Visor fetches for it, kept in the folder
        /// given; nil: it has its image's alone.
        public var agentPackages: (@Sendable (URL) -> AgentPackageStore)?
        /// What's free where a path is; nil when it can't be told.
        public var freeBytes: @Sendable (URL) -> Int? = {
            (try? FileManager.default.attributesOfFileSystem(forPath: $0.path))?[.systemFreeSize].flatMap { ($0 as? NSNumber)?.intValue }
        }
        /// The kernel and init filesystem pinned (the build's; a test's own).
        public var pins: ContainerPins
        public var backend: any ContainerBackend
        /// The settings as they are now.
        public var configuration: @Sendable () -> ContainerEngineConfiguration
        /// The sessions placed in the container (step 4's): it isn't idle
        /// while there are any, and a server's start starts it for them.
        public var placedSessions: @Sendable () async -> Int
        /// This Mac's open files; nil where they aren't known (not a Mac).
        public var openFiles: @Sendable () -> HostOpenFiles?
        public var now: @Sendable () -> Date
        /// Each line says which container it's about: two log side by side.
        public let log: @Sendable (String) -> Void
        /// Says something to the owner, on their devices (the server's push).
        public var tellOwner: @Sendable (String) -> Void = { _ in }
        /// How long the egress check may take, each try.
        public var checkTimeout: Duration
        /// The pause between the egress check's tries.
        public var checkRetryPause: Duration
        /// How long after a start its devices are looked at: once the
        /// sessions that start with it have.
        public var devicesPause: Duration = .seconds(120)
        /// The seconds launchd gives this process between its TERM and its
        /// KILL, as launchd itself says; nil where it isn't known, or where
        /// an update's watch may send the KILL sooner.
        public var termGrace: @Sendable () -> Int? = { nil }
        /// How long a VM is asked again whether it's gone, before it's taken
        /// for one that stays.
        public var goneWithin: Duration = goneLimit
        static let goneLimit: Duration = .seconds(5)

        public init(name: String = ContainerEngine.name, host: ContainerHost, locate: @escaping @Sendable () throws -> ContainerLayout, linuxPrograms: URL?, version: String,
                    sessions: String, sessionsOnHost: String? = nil, relaySocket: URL, relayToken: @escaping @Sendable () -> String?,
                    driverSocket: URL? = nil, driverPort: Int = 7434, authorities: @escaping @Sendable () -> [URL] = { [] },
                    assets: any ContainerAssetBackend, pins: ContainerPins = .current, backend: any ContainerBackend,
                    configuration: @escaping @Sendable () -> ContainerEngineConfiguration,
                    placedSessions: @escaping @Sendable () async -> Int = { 0 },
                    openFiles: @escaping @Sendable () -> HostOpenFiles? = { nil }, now: @escaping @Sendable () -> Date = { Date() },
                    log: @escaping @Sendable (String) -> Void = { _ in }, checkTimeout: Duration = .seconds(20),
                    checkRetryPause: Duration = .seconds(2)) {
            self.name = name
            self.host = host
            self.locate = locate
            self.linuxPrograms = linuxPrograms
            self.version = version
            self.sessions = sessions
            self.sessionsOnHost = sessionsOnHost ?? sessions
            self.relaySocket = relaySocket
            self.relayToken = relayToken
            self.driverSocket = driverSocket ?? relaySocket.deletingLastPathComponent().appendingPathComponent("driver.sock")
            self.driverPort = driverPort
            self.authorities = authorities
            self.assets = assets
            self.pins = pins
            self.backend = backend
            self.configuration = configuration
            self.placedSessions = placedSessions
            self.openFiles = openFiles
            self.now = now
            self.log = { line in
                let ours = "container: "
                log(line.hasPrefix(ours) ? "container \(name): " + line.dropFirst(ours.count) : line)
            }
            self.checkTimeout = checkTimeout
            self.checkRetryPause = checkRetryPause
        }
    }
}

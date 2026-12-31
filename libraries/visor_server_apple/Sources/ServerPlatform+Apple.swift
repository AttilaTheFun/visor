import Foundation
import os
import VisorProtocol
import VisorServer
import VisorServerPOSIX
import VisorSystem

extension ServerPlatform {
    /// A Mac's, for the menu bar app (and the staging server): the Network
    /// framework's sockets, POSIX signals, the keychain,
    /// CryptoKit and URLSession for pushes, ImageIO, the kernel's word on
    /// files, the system log, and the agents' host from the bundle.
    /// The app's version and build, from its bundle ("0.31 (8)").
    static var bundleVersion: String {
        guard let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return "" }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return VersionTitle.of(version: short, build: build)
    }

    /// `lifecycle`: the app's relauncher, unless the server runs as the
    /// server agent (`Visor --server`), which launchd restarts. `data`: the
    /// data folder (Visor.app's on the Visor volume once it's there:
    /// VisorFolders); Application Support's Visor unless given.
    public static func apple(secrets: any SecretStore = KeychainSecrets(), lifecycle: any ServerLifecycle = AppRelauncher(),
                             data given: URL? = nil) -> ServerPlatform {
        let logger = Logger(subsystem: "com.LoganShire.Visor", category: "server")
        let data = given ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Visor")
        return ServerPlatform(
            listening: NetworkListening(),
            processes: POSIXProcessSignals(),
            secrets: secrets,
            fetching: URLSessionFetching(),
            fetchElsewhere: { try await POSIXElsewhere.fetch($0) },
            pushSigning: CryptoKitPushSigning(),
            images: ImageIOMeasuring(),
            files: DispatchFileWatching(),
            tools: MacTools(),
            host: HostDetails(name: Host.current().localizedName ?? ProcessInfo.processInfo.hostName, system: "macos", version: bundleVersion, dataDirectory: data,
                              addresses: { NetworkAddresses.all().map(\.address) },
                              networkAddresses: { NetworkAddresses.all().map { NetworkAddress(address: $0.address, interface: $0.name) } },
                              localNetworkName: { LocalNetworkName.current() }, resolve: { POSIXResolver.ipv4($0) },
                              place: { POSIXElsewhere.place(of: $0) }),
            lifecycle: lifecycle,
            // In the app's bundle, beside its own program.
            agentHosts: POSIXAgentHosting(program: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/visor-agent-host", isDirectory: false).path),
            // At notice, which the system keeps on disk (info is held in
            // memory only, and gone when it is wanted).
            log: { line in logger.notice("\(line, privacy: .public)") }
        )
    }
}

// Visor on the Mac: a menu bar app, the eye
// in the bar with the server's menu, whose window is Visor's macOS client,
// and the Mac's Visor server under both, in the app's own process (0.72.1:
// LocalServer; started at login and after a crash by the app's launchd
// agent, MacAppInstance), each keeping what it has in places of its own
// (MacPlaces). The menu, Settings and the window are the server's clients
// alike, at its socket file.

import AppKit
import DiskVolumes
import ShireworksKit
import SwiftUI
import VisorClient
import VisorProtocol
import VisorServer
import VisorServerPOSIX
import VisorServices
import VisorSocketFile
import VisorSpeechModels
import VisorUI
import VisorVoice

/// Started by VisorMacMain, once it's no command or agent of its own, and
/// the only instance.
struct VisorMacApp: App {
    /// This Mac's server, in the app (LocalServer).
    private let local: LocalServer
    @State private var store: VisorStore
    /// The server's life, the client's pushes and the Dock icon.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// The window that is Visor's client.
    static let mainWindow = "main"

    /// Where a bug reported from the menu, with no window open, is filed:
    /// the Info.plist's ShireworksRepository (CI stamps it in), else this
    /// repository.
    static var reportRepository: String { CrashesConfiguration.main.repository ?? "AttilaTheFun/visor" }

    /// This app's version and build ("0.31 (8)").
    static var bundleVersion: String {
        guard let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return "" }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return VersionTitle.of(version: short, build: build)
    }

    init() {
        // Where Visor's things are, the home folder's moved onto the Visor
        // volume first (MacPlaces), unless the server agent of the builds
        // before may still be serving from them; the server's own: its
        // keychain items, and its log. Then the server, before anything asks
        // for it: made here, or once the server agent is handed back
        // (LocalServer, MacServer).
        let agentMayBeThere = LocalServer.agentMayBeThere
        let missing = MacServer.prepare(runsServer: !agentMayBeThere && MacAppInstance.noServer == nil, client: true)
        // Its log among Visor's, on the volume: none while the volume holding
        // Visor's data is missing (nothing goes in the home folder instead).
        if !missing { MacServer.logToFile() }
        MacPlaces.emptyTemporary(log: ServerPlatform.current.log)
        // What's left in the home folder from before the volume, said
        // (Settings › General lists it, and moves it to the Trash when asked).
        let leftovers = MacPlaces.folders.homeLeftovers(bundleID: MacPlaces.own, measuring: false)
        if !leftovers.isEmpty {
            ServerPlatform.current.log("left in the home folder from before the Visor volume: "
                + leftovers.map(\.path).joined(separator: ", ") + " (Settings › General moves them to the Trash)")
        }
        // With the data on a volume that isn't mounted (at login it can come
        // after the app), Visor waits for it, saying so, rather than serve
        // from an empty folder or end and be started again by launchd every
        // minute with nothing shown (LocalServer.waitForVolume).
        let local = LocalServer.shared
        self.local = local
        // Opened by hand with the volume missing: Visor waits for it, with no
        // server, and opens again once it's mounted (LocalServer).
        local.begin(agentMayBeThere: agentMayBeThere, volumeMissing: missing)
        // The client's own: its cache and its keychain items. Then its
        // services, which the store connects through. Its cache in memory
        // while the volume is missing, never in the home folder.
        AgentServerConnection.cache = missing ? .inMemory() : .open(named: "messages", in: MacPlaces.folder("Client"))
        // An export's staging on the Visor volume (emptied at each start).
        SessionExport.staging = MacPlaces.folders.temporary
        // The client's other short-lived files there too (attachments'
        // previews, drops, thumbnails).
        ClientTemporaryFolder.given.withLock { $0 = MacPlaces.folders.temporary }
        // The speech models on the Visor volume (Caches/SpeechModels), and
        // those downloaded before 0.89 to Application Support moved there,
        // once: nothing is downloaded again.
        // While the volume is missing, its folder there all the same: a
        // download is refused (/Volumes is the system's) rather than put in
        // the home folder, and nothing is moved.
        if missing {
            SpeechModelStore.placedFolder = URL(fileURLWithPath: VolumeRole.visor.mountPoint, isDirectory: true)
                .appendingPathComponent("Caches/SpeechModels", isDirectory: true)
        } else {
            SpeechModelStore.placedFolder = MacPlaces.folder("SpeechModels")
            Task { await SpeechModelStore.shared.takeModels(from: SpeechModelStore.defaultFolder) }
        }
        // This Mac's own server at its socket file (SocketFileURL), with the
        // app's key; every other computer as before.
        let socketFile = SocketFileHTTPService(connect: { await POSIXUnixSocket.connect($0) }, headers: { MacAppKey.headers })
        let socketFileChannel = SocketFileSocketService(connect: { await POSIXUnixSocket.connect($0) }, headers: { MacAppKey.headers })
        installVisorServices(socket: SocketFileRoutedSocketService(socketFile: socketFileChannel, other: NativeVisorSocketService()),
                             http: SocketFileRoutedHTTPService(socketFile: socketFile, other: NativeVisorHTTPService()),
                             settings: MacClientSettings(moving: !VisorFixture.active),
                             notifications: NativeVisorNotificationService(), ssh: NativeVisorSSHService(), network: NativeVisorNetworkService(),
                             dictation: WhisperDictationService(microphone: NativeVisorMicrophone(), cleanup: NativeVisorTextCleanup()), deviceName: Host.current().localizedName ?? "",
                             appVersion: Self.bundleVersion, platformName: "macOS")
        if let service = FixtureContainer.service { VisorHost.http = service }
        if !VisorFixture.active {
            // (The push token is asked for once launched: AppDelegate.)
            VisorHost.notifications?.requestPermission()
        }
        // The welcome is this Mac's: its server a password away.
        VisorOnboardings.current = MacOnboarding(local: local)
        let store = VisorStore()
        _store = State(initialValue: store)
        // This Mac's server among the computers, without pairing. (agent-proxy
        // runs inside it, folded in as it starts: MacServer.run.)
        if !VisorFixture.active {
            local.follow(in: store)
            // Push-to-talk from anywhere, into the session on screen.
            MacVoiceShortcut.shared.start(store: store)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            VisorMenu(local: local)
        } label: {
            // The waveform while the voice shortcut listens.
            Image(systemName: MacVoiceShortcut.shared.phase == .idle ? (local.serving ? "eye" : "eye.slash") : "waveform")
        }
        Window("Visor", id: Self.mainWindow) {
            Group {
                if FixtureContainer.shown { FixtureContainer() } else { VisorRootView() }
            }
                .environment(store)
                // As narrow as the content goes (320, the narrowest an iPad
                // app gets in Stage Manager: Logan, 27 Nov 2026) with the
                // sidebar hidden; with it shown, the sidebar's room too, and
                // the pane a sheet where it has no room beside the content
                // (VisorRootView, NarrowWindow). It opens at its default
                // size, below.
                .frame(minWidth: 320, minHeight: 480)
                // visor://connect?code=… — a connection code from a QR code
                // or a link adds that computer; visor://sign-in shows a
                // computer's settings.
                .onOpenURL { url in store.open(url.absoluteString) }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .background(SceneOpeners())
                // A picture's narrow window, narrowed once it is up.
                .task { await FixtureWindow.narrow() }
                // Shireworks Kit: crashes and Help › Report a Bug… (below)
                // filed as issues in the Info.plist's ShireworksRepository,
                // and Shireworks' offers of an update answered as
                // VisorUpdates registered (CI's builds to publish carry the
                // keys: tools/shared_sign_in, tools/signing).
                .shireworks()
        }
        .handlesExternalEvents(matching: ["*"])
        // No launch shows it (docs/menu-bar-app.md), but an update's relaunch
        // with the window open: Open Visor, opening Visor again, a
        // notification or a link does (MacAppInstance.showsWindow).
        .defaultLaunchBehavior(MacAppInstance.showsWindow ? .presented : .suppressed)
        // Never restored from the launch before: whether it shows is the
        // launch's to say (above), not what was open when Visor last went,
        // so launchd's launch at login keeps to the menu bar.
        .restorationBehavior(.disabled)
        // The sidebar, and a thread about as wide as the transcript grows;
        // a picture's own width where the fixture names one (its
        // fixture.width: the content at its narrowest, FixtureWindow).
        .defaultSize(width: FixtureWindow.openingWidth ?? 1200, height: 820)
        .commands {
            // ⌘Q quits Visor, as the menu's Quit Visor does (docs/menu-bar-app.md):
            // the server in the app ends its agents first (AppDelegate).
            // A session as one file (Session archive v1), and one imported
            // to restore: the view opens each (VisorRootView).
            CommandGroup(after: .newItem) {
                Divider()
                Button("Export…") { store.exportRequested = true }
                    .disabled(store.viewedSession == nil)
                Button("Import…") { store.importRequested = true }
                    .disabled(store.connectedServers.isEmpty)
            }
            CommandMenu("Computers") {
                ForEach(store.servers) { host in
                    Button("\(host.record.name.isEmpty ? host.record.address : host.record.name) — \(host.state.label)") {
                        host.disconnect()
                        host.connect()
                    }
                }
                if !store.servers.isEmpty { Divider() }
                Button(AgentServerProviderUIs.addTitle + "…") { store.addingServer = true }
                    .keyboardShortcut(",", modifiers: [.command, .shift])
            }
            // Help › Report a Bug… (⌥⌘B).
            ShakeKitCommands()
        }
        Settings {
            ServerSettingsPane(local: local)
        }
        // Report a Bug… with every window closed (the menu's button,
        // VisorMenu, or Help's command): Shireworks Kit's own window.
        ShakeKitReportWindow(repository: Self.reportRepository)
    }
}

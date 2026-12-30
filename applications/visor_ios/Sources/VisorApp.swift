// The client's shell: the store of computers in the environment, the
// shared root view. One @main per platform, on shared sources.

import SwiftUI
import VisorClient
import VisorProtocol
import VisorServices
import VisorUI
import VisorVoice
#if os(iOS)
import ShireworksKit
#endif

#if os(iOS)
@main
struct VisorApp: App {
    @State private var store: VisorStore
    /// Where the system hands over the push token and the notification
    /// the user opened (PushDelegate).
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var pushDelegate

    /// This app's version and build ("0.31 (8)").
    static var bundleVersion: String {
        guard let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return "" }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return VersionTitle.of(version: short, build: build)
    }

    init() {
        // The host's services first: the store connects through them.
        installVisorServices(socket: NativeVisorSocketService(), http: NativeVisorHTTPService(), settings: NativeVisorSettingsService(),
                             notifications: NativeVisorNotificationService(), widget: WidgetFeed(), ssh: NativeVisorSSHService(), network: NativeVisorNetworkService(),
                             dictation: WhisperDictationService(microphone: NativeVisorMicrophone(), cleanup: NativeVisorTextCleanup()), deviceName: UIDevice.current.name,
                             appVersion: Self.bundleVersion, platformName: UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS")
        // Asked once, at first launch: turns finished, goals done, agents
        // waiting for approval.
        // (Not for screenshot tests, which a prompt would cover.)
        if !VisorFixture.active {
            VisorHost.notifications?.requestPermission()
            // A token for pushes, which each computer is given.
            VisorHost.notifications?.registerForRemoteNotifications()
        }
        _store = State(initialValue: VisorStore())
    }

    var body: some Scene {
        WindowGroup {
            VisorRootView()
                // A picture's own width, the narrowest iPhone's (its
                // fixture.width); nil, the screen's, otherwise.
                .frame(width: VisorFixture.windowWidth.map { CGFloat($0) })
                .environment(store)
                // visor://connect?code=… — scanning a Mac's QR code with
                // the camera opens this, and adds that computer;
                // visor://sign-in shows a computer's settings.
                .onOpenURL { url in store.open(url.absoluteString) }
                // Shireworks Kit: crashes and a shake filed as issues in
                // the Info.plist's ShireworksRepository, and the build
                // written for Shireworks (CI's builds to publish carry the
                // keys: tools/shared_sign_in, tools/signing).
                .shireworks()
        }
    }
}
#endif

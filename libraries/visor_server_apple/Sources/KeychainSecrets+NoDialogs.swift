// The keychain never asks the person from a server's process. A login
// keychain item whose access list doesn't trust this build (made or
// re-saved by another program: the `security` tool, an older signing)
// brings up "… wants to use your confidential information …", and the
// read waits for it: on the main actor, with the window frozen behind
// it and nothing logged (the Mini's 0.76.2 update, 2 Dec 2026). Neither
// kSecUseAuthenticationUIFail nor an LAContext that allows no interaction
// stops that dialog (checked on macOS 27 in a Nimbus VM); turning the
// process's keychain interaction off does, the read failing at once
// (errSecAuthFailed), so it's turned off for the app and the server
// agent, and such an item is logged by name instead: what to do is to
// re-save it from Visor, or allow Visor in its access list.

#if os(macOS)
import Darwin
import Foundation
import Security
import Synchronization

extension KeychainSecrets {
    /// Told once for each item the keychain refused this process without
    /// asking: its key, and why. Set by the app (its log).
    public static var refused: (@Sendable (_ key: String, _ why: String) -> Void)? {
        get { told.withLock { $0.refused } }
        set { told.withLock { $0.refused = newValue } }
    }
    /// Who's told, and the items told of already.
    private static let told = Mutex<(refused: (@Sendable (String, String) -> Void)?, keys: Set<String>)>((nil, []))

    /// The keychain told never to ask the person in this process
    /// (`SecKeychainSetUserInteractionAllowed(false)`, through dlsym, as
    /// it's deprecated): whether that was done.
    @discardableResult
    public static func neverAsk() -> Bool {
        typealias SetAllowed = @convention(c) (DarwinBoolean) -> OSStatus
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainSetUserInteractionAllowed") else { return false }
        return unsafeBitCast(symbol, to: SetAllowed.self)(false) == errSecSuccess
    }

    /// Whether `status` is the keychain refusing for want of the person's
    /// leave (interaction off: errSecAuthFailed, or errSecInteractionNotAllowed).
    static func isRefusedWithoutAsking(_ status: OSStatus) -> Bool {
        status == errSecAuthFailed || status == errSecInteractionNotAllowed
    }

    /// `refused` told of `key`, once per process.
    static func tellRefused(_ key: String, service: String, status: OSStatus) {
        let refused = told.withLock { $0.keys.insert(service + "/" + key).inserted ? $0.refused : nil }
        guard let refused else { return }
        refused(key, "the login keychain's \(service) item \(key) doesn't trust this build of Visor (keychain error \(status)), "
            + "and Visor never asks: save it again from Visor, or add Visor to its Access Control in Keychain Access")
    }
}
#endif

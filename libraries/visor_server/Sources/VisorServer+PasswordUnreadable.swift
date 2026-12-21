// A password kept but unreadable at the start: on a Mac, a login keychain
// that is locked (Visor never asks to unlock it, KeychainSecrets+NoDialogs)
// or an item that doesn't trust this build. Not the same as none set:
//
// - the port is served all the same, and every sign-in with a password is
//   refused (the password held is empty, which no bearer matches; the
//   socket file's own clients, the app and SSH, are let in as ever);
// - why is said in the log and the menu (`lastError`), with what to do;
// - it's read again every `passwordRereadInterval` until it reads (the
//   keychain unlocked), when sign-ins are taken from then on, no restart;
//   or until it's gone (none kept now), or a new one is set.
//
// The signing keys (SigningKeys.retryInterval) and agent-proxy's items
// (KeptSecret) are read again on their own the same way.

import Foundation

extension VisorServer {
    /// How often an unreadable password is read again.
    static var passwordRereadInterval: Duration = .seconds(30)

    /// What the menu and the log say while the password can't be read.
    static func passwordUnreadableNotice(_ why: String) -> String {
        "Visor can't read its password (\(why)), so every sign-in on its port is refused until it can. It's read again every "
            + "\(Int(passwordRereadInterval.components.seconds)) seconds: once it reads (the login keychain unlocked), sign-ins "
            + "work again with no restart. If the item doesn't trust this build, set the password again in Settings."
    }

    /// Reading the password again until it reads, once (a second call while
    /// it runs does nothing).
    func watchUnreadablePassword() {
        guard let why = passwordUnreadable, passwordReread == nil else { return }
        lastError = Self.passwordUnreadableNotice(why)
        Self.log("password: " + Self.passwordUnreadableNotice(why))
        passwordReread = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.passwordRereadInterval)
                guard let self, !Task.isCancelled else { return }
                if self.rereadPassword() { return }
            }
        }
    }

    /// The password read again: whether that settled it (read, gone, or
    /// set meanwhile).
    @discardableResult
    func rereadPassword() -> Bool {
        guard passwordUnreadable != nil else { passwordReread = nil; return true }
        let kept = Self.keptPassword()
        if let why = kept.unreadable {
            if why != passwordUnreadable {
                passwordUnreadable = why
                lastError = Self.passwordUnreadableNotice(why)
            }
            return false
        }
        let notice = lastError
        passwordUnreadable = nil
        passwordReread = nil
        if notice?.hasPrefix("Visor can't read its password") == true { lastError = nil }
        if kept.password.isEmpty {
            Self.log("password: it reads again, and none is kept now: set one in Settings")
        } else {
            // Held as read: not written back (`password`'s didSet).
            holdingReadPassword = true
            password = kept.password
            holdingReadPassword = false
            Self.log("password: it reads again: sign-ins on the port are taken")
        }
        return true
    }

    /// A password set while the kept one couldn't be read: the wait ends,
    /// and the notice goes.
    func passwordSetWhileUnreadable() {
        passwordUnreadable = nil
        passwordReread?.cancel()
        passwordReread = nil
        if lastError?.hasPrefix("Visor can't read its password") == true { lastError = nil }
        Self.log("password: a new one was set while the kept one couldn't be read")
    }
}

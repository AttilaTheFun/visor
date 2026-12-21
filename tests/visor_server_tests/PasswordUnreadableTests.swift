// A password kept but unreadable at the start (a locked login keychain on a
// Mac, which Visor never asks to unlock): the port is served all the same,
// every sign-in with a password is refused, the menu says why (and doesn't
// ask for a password, as one is kept), and it's read again until it reads,
// when sign-ins are taken with no restart and nothing is written back. A
// password set meanwhile ends the wait.

import Foundation
import Synchronization
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

/// Secrets whose password can't be read while `locked`, as a locked
/// keychain's.
private final class LockableSecrets: SecretStore {
    private let state = Mutex<(locked: Bool, writes: [String])>((true, []))
    private let memory = MemorySecrets()

    var locked: Bool {
        get { state.withLock { $0.locked } }
        set { state.withLock { $0.locked = newValue } }
    }

    var writes: [String] { state.withLock { $0.writes } }

    func get(_ key: String) -> String? { locked ? nil : memory.get(key) }

    func set(_ key: String, _ value: String?) {
        state.withLock { $0.writes.append(key) }
        memory.set(key, value)
    }

    /// Kept without counting as a write: what was there before the start.
    func keep(_ key: String, _ value: String) { memory.set(key, value) }

    func lookup(_ key: String) -> SecretLookup {
        locked ? .unreadable("the login keychain is locked") : memory.lookup(key)
    }
}

extension ServerTests {
@Suite(.serialized) @MainActor final class PasswordUnreadableTests {
    private var root: URL!
    private let secrets = LockableSecrets()

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-password-unreadable-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        secrets.keep("password", "kept-pw")
        VisorServer.secrets = secrets
    }

    isolated deinit {
        VisorServer.passwordRereadInterval = .seconds(30)
        try? FileManager.default.removeItem(at: root)
    }

    private func signIn(_ server: VisorServer, _ bearer: String) -> Bool {
        server.authorized(HTTPRequest(method: "GET", path: "/api/sessions", headers: ["authorization": "Bearer " + bearer], body: "", trusted: false))
    }

    @Test func itServesThePortRefusesSignInsAndSaysWhy() async throws {
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        server.start()
        #expect(server.passwordUnreadable == "the login keychain is locked")
        #expect(server.listening, "the port is served though the password can't be read")
        #expect(!signIn(server, "kept-pw"), "no sign-in while it can't be read")
        #expect(!signIn(server, "anything"))
        #expect(server.controls.passwordUnreadable && server.controls.hasPassword, "kept: no password is asked for")
        #expect(server.lastError?.contains("can't read its password (the login keychain is locked)") == true, "\(server.lastError ?? "")")
        #expect(!secrets.writes.contains("password"), "nothing written over it")
    }

    @Test func itReadsItAgainOnceUnlockedWithNoRestart() async throws {
        VisorServer.passwordRereadInterval = .milliseconds(50)
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        server.start()
        try await Task.sleep(for: .milliseconds(150))
        #expect(server.passwordUnreadable != nil, "still locked: still waiting")
        secrets.locked = false
        var read = false
        for _ in 0..<100 where !read {
            try await Task.sleep(for: .milliseconds(20))
            read = server.passwordUnreadable == nil
        }
        #expect(read, "read again within the interval")
        #expect(signIn(server, "kept-pw"), "sign-ins taken once it reads")
        #expect(!signIn(server, "wrong"))
        #expect(server.lastError == nil, "the notice gone")
        #expect(!server.controls.passwordUnreadable)
        #expect(!secrets.writes.contains("password"), "held as read, not written back")
    }

    @Test func aPasswordSetMeanwhileEndsTheWait() async throws {
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        server.start()
        server.password = "new-pw"
        #expect(server.passwordUnreadable == nil && server.passwordReread == nil)
        #expect(server.lastError == nil)
        #expect(signIn(server, "new-pw"))
        #expect(secrets.writes.contains("password"), "a person's password is kept")
    }

    @Test func noneKeptIsStillNone() async throws {
        secrets.locked = false
        secrets.set("password", nil)
        let server = VisorServer(port: ServerTestCase.freePort())
        defer { server.stop() }
        server.start()
        #expect(server.passwordUnreadable == nil)
        #expect(!server.listening, "no password and none kept: not served, as before")
        #expect(!server.controls.hasPassword)
    }
}
}

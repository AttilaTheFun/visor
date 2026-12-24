// The server's own HTTPS, set up as Settings does it: the identity's file and
// its password in one change. The password is in place before the server
// listens with the file, and one that was wrong can be put right without a
// restart.

@testable import VisorServer
import Foundation
import Testing
import VisorProtocol
import VisorSystem

extension ServerTests {
@Suite @MainActor final class TLSPasswordTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-tls-tests-" + UUID().uuidString)
    private let listening = OpensWith("maple")
    private let server: VisorServer

    init() throws {
        TestPlatform.install()
        ServerPlatform.current.listening = listening
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("an identity".utf8).write(to: root.appendingPathComponent("id.p12"))
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        VisorServer.socketPathOverride = "/tmp/visor-tls-\(ProcessInfo.processInfo.processIdentifier).sock"
        server = VisorServer(port: 7433)
        server.password = "pearl-grove"
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private var path: String { root.appendingPathComponent("id.p12").path }

    private func ended() {
        server.stop()
        VisorServer.socketPathOverride = nil
        TestPlatform.install()
    }

    @Test func testTheFileAndItsPasswordAreSetTogether() {
        defer { ended() }
        #expect(server.listening)
        #expect(server.apply(ServerControlsChange(tlsIdentityPath: path, tlsPassword: "maple")) == nil)
        #expect(server.listening && server.lastError == nil)
        #expect(listening.passwords == ["maple"], "never tried without it")
    }

    @Test func testAWrongPasswordIsPutRightWithNoRestart() {
        defer { ended() }
        #expect(server.apply(ServerControlsChange(tlsIdentityPath: path, tlsPassword: "oak")) == nil)
        #expect(!server.listening && server.lastError != nil)
        #expect(server.apply(ServerControlsChange(tlsIdentityPath: path, tlsPassword: "maple")) == nil)
        #expect(server.listening && server.lastError == nil)
    }

    @Test func testTakingTheFileAwayListensAgain() {
        defer { ended() }
        #expect(server.apply(ServerControlsChange(tlsIdentityPath: path, tlsPassword: "oak")) == nil)
        #expect(!server.listening)
        #expect(server.apply(ServerControlsChange(tlsIdentityPath: "")) == nil)
        #expect(server.listening && server.lastError == nil)
    }
}
}

/// Listening nowhere, that takes an identity only with its password.
@MainActor
private final class OpensWith: Listening {
    private let password: String
    /// The passwords an identity came with, in order.
    private(set) var passwords: [String] = []

    init(_ password: String) { self.password = password }

    func listen(_ options: ListeningOptions, accept: @escaping @MainActor (any ByteStream) -> Void) throws -> any Listener {
        if let tls = options.tls {
            passwords.append(tls.password)
            guard tls.password == password else { throw CocoaError(.fileReadCorruptFile) }
        }
        return Nowhere()
    }

    nonisolated func answers(unixPath path: String) -> Bool { false }

    private final class Nowhere: Listener {
        func stop() {}
    }
}

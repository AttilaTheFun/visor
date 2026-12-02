// Restarts that overlap (an update's relaunch watch, a KeepAlive restart
// while the old process still exits, two copies of the app at once): a new
// listener takes the socket file's path, and the old one's teardown must
// leave the new one's file where it is. The server's own socket
// (POSIXListener, as NetworkListener on a Mac) removes its file at stop
// only if it's still the one it bound; the driver's gRPC socket removes
// nothing at stop.

import Foundation
@testable import VisorDriver
@testable import VisorServer
import VisorServerPOSIX
import VisorSystem
import Testing

@MainActor
@Suite struct SocketFileOverlapTests {
    private func folder() throws -> URL {
        // Short: a socket file's path has a limit (about 100 bytes).
        let folder = URL(fileURLWithPath: "/tmp/vs-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func anOldServerSocketsStopLeavesTheNewOnesFile() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("server.sock").path
        let old = try POSIXListening().listen(ListeningOptions(port: 0, unixPath: path)) { _ in }
        let oldFile = SocketFileIdentity.of(path)
        #expect(oldFile != nil)
        // The new one takes the path while the old one still runs.
        let new = try POSIXListening().listen(ListeningOptions(port: 0, unixPath: path)) { _ in }
        let newFile = SocketFileIdentity.of(path)
        #expect(newFile != nil && newFile != oldFile, "the new listener's own file")
        // The old one's teardown: the new one's file stays, and answers.
        old.stop()
        #expect(SocketFileIdentity.of(path) == newFile, "the old listener left the new one's file")
        #expect(POSIXUnixSocket.answers(path), "the new listener still answers at the path")
        // Its own stop removes its own file.
        new.stop()
        #expect(SocketFileIdentity.of(path) == nil)
    }

    @Test func removingIsOnlyForTheFileThatWasBound() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("s.sock").path
        #expect(!SocketFileIdentity.remove(path, ifStill: nil), "nothing bound: nothing removed")
        let listener = try POSIXListening().listen(ListeningOptions(port: 0, unixPath: path)) { _ in }
        defer { listener.stop() }
        let bound = try #require(SocketFileIdentity.of(path))
        let other = SocketFileIdentity(device: bound.device, inode: bound.inode &+ 1)
        #expect(!SocketFileIdentity.remove(path, ifStill: other), "another file's identity removes nothing")
        #expect(SocketFileIdentity.of(path) == bound)
        // Not a socket: never taken for one.
        let plain = folder.appendingPathComponent("plain").path
        FileManager.default.createFile(atPath: plain, contents: Data("x".utf8))
        #expect(SocketFileIdentity.of(plain) == nil)
    }

    @Test func anOldDriversStopLeavesTheNewOnesSocketFile() async throws {
        TestPlatform.install()
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        VisorServer.storeRoot = folder
        VisorServer.secrets = MemorySecrets()
        let path = folder.appendingPathComponent("driver.sock").path
        let first = ServerTestCase.freePort(), second = ServerTestCase.freePort()
        let old = VisorDriver.Listening(host: "127.0.0.1", port: Int(first), url: "http://127.0.0.1:\(first)", harness: "echo", socket: path)
        old.listen()
        let oldFile = await serving(old, at: path)
        #expect(oldFile != nil, "the old driver at its socket file")
        let new = VisorDriver.Listening(host: "127.0.0.1", port: Int(second), url: "http://127.0.0.1:\(second)", harness: "echo", socket: path)
        new.listen()
        let newFile = await serving(new, at: path, other: oldFile)
        #expect(newFile != nil, "the new driver took the path")
        old.stop()
        #expect(await old.stopped(), "the old driver ended")
        #expect(SocketFileIdentity.of(path) == newFile, "the old driver's teardown left the new one's file")
        #expect(new.nativeURL == "unix://" + path, "the new driver still serves at the path")
        new.stop()
        #expect(await new.stopped(), "the new driver ended")
    }

    /// The socket file at `path` once `listening` says it serves there (no
    /// raw connection to a gRPC server being stopped), and it isn't `other`
    /// (the one before it); nil within five seconds otherwise.
    private func serving(_ listening: VisorDriver.Listening, at path: String, other: SocketFileIdentity? = nil) async -> SocketFileIdentity? {
        for _ in 0..<100 {
            if listening.nativeURL == "unix://" + path, let file = SocketFileIdentity.of(path), file != other { return file }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }
}

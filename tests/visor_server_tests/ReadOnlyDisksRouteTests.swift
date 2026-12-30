// The read-only disk routes (VisorServer+ContainerReadOnlyDisks): adding
// reads the whole file and compares the SHA-256 (both shown when wrong),
// removing takes it out of the list, and Check Again reads it afresh. No
// container engine is needed: the file is on this Mac and the list is a
// setting.

import Foundation
import VisorProtocol
@testable import VisorServer
import VisorSystem
import Testing

extension ServerTests {
@Suite @MainActor final class ReadOnlyDisksRouteTests {
    private var server: VisorServer!
    private var root: URL!
    private var file: URL!
    private var sha = ""

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-ro-disks-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        server = VisorServer(port: ServerTestCase.freePort())
        server.password = "pw"
        file = root.appendingPathComponent("data.ext4")
        try Data("a read-only disk's contents".utf8).write(to: file)
        sha = try ReadOnlyDiskFile.sha256(path: file.path)
    }

    isolated deinit {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func rest(_ method: String, _ path: String, body: String = "") async -> HTTPResponse {
        let request = HTTPRequest(method: method, path: path, headers: ["authorization": "Bearer pw"], body: body, trusted: false)
        return await withCheckedContinuation { done in server.route(request) { done.resume(returning: $0) } }
    }

    private func add(path: String? = nil, place: String = "/opt/data", sha256: String? = nil) async -> HTTPResponse {
        var o: [String: JSONValue] = ["place": .string(place)]
        o["path"] = .string(path ?? file.path)
        o["sha256"] = .string(sha256 ?? sha)
        return await rest("POST", "/api/container/read-only-disks", body: JSONValue.object(o).encoded())
    }

    private func disks(_ response: HTTPResponse) -> [ContainerReadOnlyDisk] {
        parseJSON(response.body).flatMap(ServerControls.init(json:))?.settings.containerReadOnlyDisks ?? []
    }

    @Test func addingWithTheRightChecksumKeepsIt() async throws {
        let response = await add()
        #expect(response.status == 200, response.body)
        let kept = disks(response)
        #expect(kept.map(\.place) == ["/opt/data"])
        #expect(kept.first?.sha256 == sha)
        // Its identity was captured (not the zeros the client sent).
        #expect((kept.first?.size ?? 0) > 0)
        // And it's in the server's settings.
        #expect(server.settings.container?.disks.map(\.place) == ["/opt/data"])
    }

    @Test func addingWithAWrongChecksumIsRefusedShowingBoth() async {
        let wrong = String(repeating: "cd", count: 32)
        let response = await add(sha256: wrong)
        #expect(response.status == 400)
        #expect(response.body.contains(sha) && response.body.contains(wrong))
        #expect(server.settings.container?.disks.isEmpty ?? true)
    }

    @Test func addingAtARefusedPlaceIsRefused() async {
        #expect(await add(place: "/etc").status == 400)
        #expect(server.settings.container?.disks.isEmpty ?? true)
    }

    @Test func aMissingFileIsRefused() async {
        #expect(await add(path: "/no/such/file.ext4").status == 400)
    }

    @Test func removingTakesItOutOfTheList() async {
        #expect(await add().status == 200)
        let response = await rest("POST", "/api/container/read-only-disks/remove", body: JSONValue.object(["place": .string("/opt/data")]).encoded())
        #expect(response.status == 200)
        #expect(disks(response).isEmpty)
        #expect(server.settings.container?.disks.isEmpty ?? true)
        // The file is left alone.
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func checkAgainMatchesWhenUnchangedAndRefusesWhenChanged() async throws {
        #expect(await add().status == 200)
        let same = await rest("POST", "/api/container/read-only-disks/check", body: JSONValue.object(["place": .string("/opt/data")]).encoded())
        #expect(same.status == 200, same.body)
        // Change the file: its checksum no longer matches.
        try Data("something else entirely".utf8).write(to: file)
        let changed = await rest("POST", "/api/container/read-only-disks/check", body: JSONValue.object(["place": .string("/opt/data")]).encoded())
        #expect(changed.status == 400)
        // It stays in the list (off, to be fixed), not removed.
        #expect(server.settings.container?.disks.map(\.place) == ["/opt/data"])
    }
}
}

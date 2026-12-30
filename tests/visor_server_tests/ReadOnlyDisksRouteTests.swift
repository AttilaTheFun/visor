// The read-only disk routes (VisorServer+ContainerReadOnlyDisks): adding and
// Check Again validate at once and read the whole file in the background (its
// progress in the container status), one at a time, with Cancel; removing
// takes a disk out of the list. No container engine is needed: the file is on
// this Mac and the list is a setting.

import Foundation
import VisorContainerCore
import VisorProtocol
@testable import VisorServer
import Testing

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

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
        server.readOnlyDiskReader = ReadOnlyDiskFile()
        file = root.appendingPathComponent("data.ext4")
        try Self.ext4Image().write(to: file)   // a sound image: the Add route checks the superblock
        sha = try ReadOnlyDiskFile().read(path: file.path).sha256
    }

    /// A made-up ext4 image: a file whose superblock (1024 bytes at offset
    /// 1024) carries the few fields the reader checks. A sound one has
    /// `blocks * 1024 == fileBytes`.
    static func ext4Image(fileBytes: Int = 4096, magic: UInt16 = 0xEF53, blocks: UInt64 = 4, incompat: UInt32 = 0) -> Data {
        var data = Data(count: fileBytes)
        func put16(_ v: UInt16, at o: Int) { data[o] = UInt8(v & 0xff); data[o + 1] = UInt8((v >> 8) & 0xff) }
        func put32(_ v: UInt32, at o: Int) { for i in 0..<4 { data[o + i] = UInt8((v >> (8 * i)) & 0xff) } }
        if data.count >= 2048 {
            put32(UInt32(truncatingIfNeeded: blocks), at: 1024 + 0x4)
            put16(magic, at: 1024 + 0x38)
            put32(incompat, at: 1024 + 0x60)
        }
        return data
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

    private func check(_ place: String = "/opt/data") async -> HTTPResponse {
        await rest("POST", "/api/container/read-only-disks/check", body: JSONValue.object(["place": .string(place)]).encoded())
    }

    /// Waits for the background reading to finish (committed and cleared, or
    /// stopped with a reason).
    private func waitForRead(timeout: Duration = .seconds(10)) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let job = server.readOnlyDiskJob {
                if job.work.phase == .failed { return }
            } else {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func addingWithTheRightChecksumReadsThenKeepsIt() async throws {
        #expect(await add().status == 200)        // validated; the reading started
        #expect(server.settings.container?.disks.isEmpty ?? true, "not kept until the read matches")
        try await waitForRead()
        #expect(server.readOnlyDiskJob == nil, "cleared on success")
        let kept = server.settings.container?.disks ?? []
        #expect(kept.map(\.place) == ["/opt/data"])
        #expect(kept.first?.sha256 == sha)
        // Its identity was captured (not the zeros the client sent).
        #expect((kept.first?.size ?? 0) > 0)
    }

    @Test func addingWithAWrongChecksumFailsShowingBoth() async throws {
        let wrong = String(repeating: "cd", count: 32)
        #expect(await add(sha256: wrong).status == 200)   // validation passes; the read decides
        try await waitForRead()
        let work = try #require(server.readOnlyDiskJob?.work)
        #expect(work.phase == .failed)
        #expect((work.message?.contains(sha) ?? false) && (work.message?.contains(wrong) ?? false))
        #expect(server.settings.container?.disks.isEmpty ?? true)
    }

    @Test func addingAtARefusedPlaceIsRefusedAtOnce() async {
        #expect(await add(place: "/etc").status == 400)
        #expect(server.readOnlyDiskJob == nil, "nothing started")
        #expect(server.settings.container?.disks.isEmpty ?? true)
    }

    @Test func aMissingFileIsRefusedAtOnce() async {
        #expect(await add(path: "/no/such/file.ext4").status == 400)
        #expect(server.readOnlyDiskJob == nil)
    }

    @Test func aBadImageIsRefusedAtOnceWithItsReason() async throws {
        let cases: [(Data, String)] = [
            (Data(count: 4096), "not an ext4 disk image"),                                    // zeros
            (Self.ext4Image(blocks: 4, incompat: 0x0004), "wasn't closed cleanly"),            // needs-recovery
            (Self.ext4Image(blocks: 999), "cut short"),                                        // says more than it holds
        ]
        for (index, (data, reason)) in cases.enumerated() {
            let bad = root.appendingPathComponent("bad-\(index).ext4")
            try data.write(to: bad)
            let response = await add(path: bad.path, place: "/opt/bad-\(index)")
            #expect(response.status == 400)
            #expect(response.body.contains(reason), "\(reason) in \(response.body)")
            #expect(server.readOnlyDiskJob == nil, "no reading started for a bad image")
            #expect(server.settings.container?.disks.isEmpty ?? true)
        }
    }

    @Test func withoutAReaderAddAndCheckRefuseClearly() async {
        server.readOnlyDiskReader = nil   // a server with no engine (Linux)
        let added = await add()
        #expect(added.status == 400)
        #expect(added.body.contains("Mac"), "says the container runs on a Mac")
        // Check: put a disk in the list first, so it reaches the reader guard.
        var container = ContainerSettings()
        container.disks = [ContainerReadOnlyDisk(path: file.path, place: "/opt/data", sha256: sha, size: 1, inode: 1, ctimeNanos: 1)]
        server.settings.container = container
        let checked = await check()
        #expect(checked.status == 400)
        #expect(checked.body.contains("Mac"))
    }

    @Test func aNamedPipeIsRefusedAndDoesntHang() async throws {
        let fifo = root.appendingPathComponent("pipe")
        #expect(mkfifo(fifo.path, 0o644) == 0)
        // Nothing ever opens it for writing; the read must not wait for a
        // writer (O_NONBLOCK), and the pipe isn't a plain file, so it's refused.
        #expect(await add(path: fifo.path, place: "/opt/pipe").status == 400)
        #expect(server.readOnlyDiskJob == nil)
    }

    @Test func onlyOneReadAtATime() async {
        // A reading job is going on (set directly, since a real read of a tiny
        // file finishes at once): a second add is refused.
        let reading = ContainerReadOnlyDisk(path: file.path, place: "/opt/other", sha256: sha, size: 0, inode: 0, ctimeNanos: 0)
        server.readOnlyDiskJob = ReadOnlyDiskJob(disk: reading, kind: .add, totalBytes: 10)
        #expect(server.readOnlyDiskJob?.work.phase == .reading)
        #expect(await add().status == 400, "busy while one is reading")
    }

    @Test func aFailedJobDoesNotBlockAndIsReplaced() async throws {
        // A wrong checksum leaves a failed job; a new add replaces it and works.
        _ = await add(sha256: String(repeating: "cd", count: 32))
        try await waitForRead()
        #expect(server.readOnlyDiskJob?.work.phase == .failed)
        #expect(await add().status == 200, "a failed job doesn't block")
        try await waitForRead()
        #expect(server.settings.container?.disks.map(\.place) == ["/opt/data"])
    }

    @Test func cancelStopsAReadingJob() async {
        let reading = ContainerReadOnlyDisk(path: file.path, place: "/opt/other", sha256: sha, size: 0, inode: 0, ctimeNanos: 0)
        server.readOnlyDiskJob = ReadOnlyDiskJob(disk: reading, kind: .add, totalBytes: 10)
        #expect(await rest("POST", "/api/container/read-only-disks/cancel").status == 200)
        #expect(server.readOnlyDiskJob == nil)
    }

    @Test func removingTakesItOutOfTheList() async throws {
        #expect(await add().status == 200)
        try await waitForRead()
        let response = await rest("POST", "/api/container/read-only-disks/remove", body: JSONValue.object(["place": .string("/opt/data")]).encoded())
        #expect(response.status == 200)
        #expect(server.settings.container?.disks.isEmpty ?? true)
        // The file is left alone.
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func checkAgainMatchesWhenUnchangedAndFailsWhenChanged() async throws {
        #expect(await add().status == 200)
        try await waitForRead()
        #expect(await check().status == 200)
        try await waitForRead()
        #expect(server.readOnlyDiskJob == nil, "a match clears the job")
        // Change the file to a different sound image: its checksum no longer
        // matches (still ext4, so Check Again reads it rather than refusing it).
        try Self.ext4Image(fileBytes: 6144, blocks: 6).write(to: file)
        #expect(await check().status == 200)
        try await waitForRead()
        #expect(server.readOnlyDiskJob?.work.phase == .failed)
        // It stays in the list (off, to be fixed), not removed.
        #expect(server.settings.container?.disks.map(\.place) == ["/opt/data"])
    }

    // Fault #2: the settings are taken afresh after the long read and validated
    // again, so a change while reading can't be undone.

    @Test func anAddWhosePlaceWasTakenWhileReadingIsRefusedAtTheEnd() throws {
        // A disk is at /opt/data already (as if added while this read ran).
        var container = ContainerSettings()
        container.disks = [ContainerReadOnlyDisk(path: "/m/other.ext4", place: "/opt/data",
                                                 sha256: sha, size: 2, inode: 2, ctimeNanos: 2)]
        server.settings.container = container
        // The finishing read for a second /opt/data add re-runs the refusal.
        let disk = ContainerReadOnlyDisk(path: file.path, place: "/opt/data", sha256: sha, size: 0, inode: 0, ctimeNanos: 0)
        let job = ReadOnlyDiskJob(disk: disk, kind: .add, totalBytes: 10)
        server.readOnlyDiskJob = job
        server.readOnlyDiskRead(job, sha256: sha, identity: .init(size: 10, inode: 10, ctimeNanos: 10), failure: nil)
        #expect(job.work.phase == .failed, "the place is taken now")
        #expect(server.settings.container?.disks.count == 1, "the one already there is untouched")
    }

    @Test func aCheckWhoseDiskWasRemovedWhileReadingFailsAtTheEnd() {
        let disk = ContainerReadOnlyDisk(path: file.path, place: "/opt/data", sha256: sha, size: 1, inode: 1, ctimeNanos: 1)
        let job = ReadOnlyDiskJob(disk: disk, kind: .check, totalBytes: 10)
        server.readOnlyDiskJob = job   // the disk is not in settings (removed meanwhile)
        server.readOnlyDiskRead(job, sha256: sha, identity: .init(size: 10, inode: 10, ctimeNanos: 10), failure: nil)
        #expect(job.work.phase == .failed)
    }
}
}

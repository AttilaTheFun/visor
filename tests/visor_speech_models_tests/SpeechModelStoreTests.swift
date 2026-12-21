// The speech models on this device: one downloaded only when asked, checked
// against its pins before it's kept, marked so a later launch trusts it
// without reading it again; one that isn't the pinned file is deleted and
// said; models from the old folder moved once and trusted; no room is said
// before anything is fetched; Cancel and Delete leave
// nothing; and the person's choice is kept, Accurate by default.

import Foundation
import Synchronization
import Testing
@testable import VisorSpeechModels

@MainActor
@Suite struct SpeechModelStoreTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("speech-store-\(UUID().uuidString)", isDirectory: true)
    private let bytes = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })

    /// A model of `bytes`, pinned to them.
    private func model(_ id: String = "fast") throws -> SpeechModel {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("pin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try bytes.write(to: file)
        return SpeechModel(id: id, title: id.capitalized, fileName: "ggml-\(id).bin", size: Int64(bytes.count),
                           sha256: try SpeechModelCheck.sha256(of: file))
    }

    /// The URLs a fetch was asked for.
    final class Asked: Sendable {
        let urls = Mutex<[URL]>([])
    }

    /// A fetch that writes `data` to a file of its own, telling halfway then done.
    private static func fetch(_ data: Data, asked: Asked = Asked()) -> SpeechModelStore.Fetch {
        { url, progress in
            asked.urls.withLock { $0.append(url) }
            progress(0.5)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("fetched-\(UUID().uuidString)")
            try data.write(to: file)
            progress(1)
            return file
        }
    }

    /// A fetch that must never be asked: it records `why` and refuses.
    private static func refusing(_ why: String) -> SpeechModelStore.Fetch {
        { _, _ in
            Issue.record(Comment(rawValue: why))
            throw CancellationError()
        }
    }

    private func makeStore(_ models: [SpeechModel], fetch: @escaping SpeechModelStore.Fetch, free: Int64? = nil,
                       defaults: UserDefaults? = nil) -> SpeechModelStore {
        SpeechModelStore(models: models, folder: folder, defaults: defaults ?? UserDefaults(suiteName: UUID().uuidString)!,
                         fetch: fetch, freeBytes: { _ in free })
    }

    private func settled(_ store: SpeechModelStore, _ model: SpeechModel) async {
        for _ in 0..<200 {
            if case .downloading = store.state(of: model) { try? await Task.sleep(for: .milliseconds(10)) } else { return }
        }
    }

    @Test func aModelIsDownloadedCheckedAndTrustedLater() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model()
        let asked = Asked()
        let store = makeStore([model], fetch: Self.fetch(bytes, asked: asked))
        #expect(store.state(of: model) == .absent && store.file(of: model) == nil, "nothing fetched until asked")
        store.download(model)
        await settled(store, model)
        #expect(store.state(of: model) == .ready)
        let file = try #require(store.file(of: model))
        #expect(try Data(contentsOf: file) == bytes)
        #expect(asked.urls.withLock { $0 } == [model.download], "from the release, by its pinned name")
        // A later launch: trusted by its size and marker, never fetched again.
        let later = makeStore([model], fetch: Self.refusing("fetched again"))
        #expect(later.state(of: model) == .ready)
        later.download(model)
        #expect(later.state(of: model) == .ready)
    }

    /// A model downloaded where the models were before (Application Support,
    /// before 0.89 on a Mac), moved to the store's folder with its marker,
    /// trusted there without a fetch; the old folder goes once empty. One
    /// that isn't a checked model stays where it was.
    @Test func modelsFromTheOldFolderAreMovedOnceAndTrusted() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model()
        let other = try self.model("accurate")
        let old = FileManager.default.temporaryDirectory.appendingPathComponent("speech-old-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: old) }
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try bytes.write(to: old.appendingPathComponent(model.fileName))
        try Data((model.sha256 + "\n").utf8).write(to: old.appendingPathComponent(model.fileName + ".checked"))
        let store = makeStore([model], fetch: Self.refusing("fetched again"))
        #expect(store.state(of: model) == .absent)
        await store.takeModels(from: old)
        #expect(store.state(of: model) == .ready)
        #expect(try Data(contentsOf: try #require(store.file(of: model))) == bytes)
        #expect(!FileManager.default.fileExists(atPath: old.path), "the old folder goes once it's empty")

        // Unchecked (no marker): left where it was, and the folder with it.
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try bytes.write(to: old.appendingPathComponent(other.fileName))
        let second = makeStore([other], fetch: Self.refusing("fetched"))
        await second.takeModels(from: old)
        #expect(second.state(of: other) == .absent)
        #expect(FileManager.default.fileExists(atPath: old.appendingPathComponent(other.fileName).path))
    }

    @Test func aFileThatIsntThePinnedOneIsDeletedAndSaid() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model()
        var other = bytes
        other[10] ^= 0xFF
        let store = makeStore([model], fetch: Self.fetch(other))
        store.download(model)
        await settled(store, model)
        guard case .failed(let why) = store.state(of: model) else {
            Issue.record("\(store.state(of: model))")
            return
        }
        #expect(why.contains("SHA-256"), "\(why)")
        #expect(!FileManager.default.fileExists(atPath: store.location(of: model).path))
    }

    @Test func noRoomIsSaidBeforeAnythingIsFetched() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model()
        let store = makeStore([model], fetch: Self.refusing("fetched with no room"),
                          free: Int64(bytes.count))
        #expect(store.roomProblem(for: model) != nil, "the file and a tenth more")
        store.download(model)
        guard case .failed(let why) = store.state(of: model) else {
            Issue.record("\(store.state(of: model))")
            return
        }
        #expect(why.contains("room"))
    }

    @Test func cancelAndDeleteLeaveNothing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model()
        let slow: SpeechModelStore.Fetch = { _, _ in
            try await Task.sleep(for: .seconds(30))
            throw CancellationError()
        }
        let store = makeStore([model], fetch: slow)
        store.download(model)
        #expect(store.state(of: model) == .downloading(fraction: 0))
        store.cancel(model)
        #expect(store.state(of: model) == .absent)
        let done = makeStore([model], fetch: Self.fetch(bytes))
        done.download(model)
        await settled(done, model)
        #expect(done.state(of: model) == .ready)
        done.delete(model)
        #expect(done.state(of: model) == .absent)
        #expect(!FileManager.default.fileExists(atPath: done.location(of: model).path))
        #expect(!FileManager.default.fileExists(atPath: done.marker(of: model).path))
    }

    @Test func theChoiceIsKeptAccurateByDefault() throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let store = makeStore([], fetch: Self.fetch(bytes), defaults: defaults)
        #expect(store.chosen == .accurate)
        store.chosen = .fast
        #expect(makeStore([], fetch: Self.fetch(bytes), defaults: defaults).chosen == .fast)
        defaults.set("tiny", forKey: SpeechModelStore.chosenKey)
        #expect(store.chosen == .accurate, "the tests' model is never the person's")
    }
}

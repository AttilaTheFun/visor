// The speech models on this device (docs/voice-input.md): which one the person
// chose, whether it's here, a download with its progress, and Delete. A model
// is downloaded the first time voice input needs it, only after the person
// says yes: into this app's own folder (Application Support on iOS, out of
// iCloud and device backups; on a Mac the folder the app places it in, the
// Visor volume's Caches/SpeechModels), checked against its pins before it's used, and marked
// checked beside it, so a later launch needn't read 550 MB again to trust it.
// Downloading is given (`fetch`): URLSession's, or a test's stand-in.

import Foundation
import Observation

@MainActor @Observable
public final class SpeechModelStore {
    /// Where a model is, as the person sees it.
    public enum State: Equatable, Sendable {
        case absent
        case downloading(fraction: Double)
        case ready
        case failed(String)
    }

    /// Fetches `url` to a file of its own, telling `progress` (0…1) as it goes.
    public typealias Fetch = @Sendable (_ url: URL, _ progress: @escaping @Sendable (Double) -> Void) async throws -> URL

    public let folder: URL
    private let models: [SpeechModel]
    private let fetch: Fetch
    private let freeBytes: @Sendable (URL) -> Int64?
    private let defaults: UserDefaults
    public private(set) var states: [String: State] = [:]
    private var downloads: [String: Task<Void, Never>] = [:]

    /// The model voice input uses: the person's choice, Accurate unless they chose.
    public var chosen: SpeechModel {
        get { defaults.string(forKey: Self.chosenKey).flatMap(SpeechModel.named).flatMap { SpeechModel.offered.contains($0) ? $0 : nil } ?? .accurate }
        set { defaults.set(newValue.id, forKey: Self.chosenKey) }
    }

    static let chosenKey = "VisorVoiceModel"

    /// Where the app keeps its models, when it says (Visor on a Mac: the
    /// Visor volume's Caches/SpeechModels): set before `shared` is first
    /// used. Nil: `defaultFolder`.
    public static var placedFolder: URL?

    /// This device's: Settings › Voice and the composer's mic share it.
    public static let shared = SpeechModelStore(folder: placedFolder ?? defaultFolder)

    public convenience init(folder: URL = SpeechModelStore.defaultFolder, defaults: UserDefaults = .standard,
                            fetch: @escaping Fetch = SpeechModelStore.urlSessionFetch,
                            freeBytes: @escaping @Sendable (URL) -> Int64? = SpeechModelStore.freeBytes) {
        self.init(models: SpeechModel.all, folder: folder, defaults: defaults, fetch: fetch, freeBytes: freeBytes)
    }

    /// The same for `models` (a test's own, small ones).
    init(models: [SpeechModel], folder: URL, defaults: UserDefaults, fetch: @escaping Fetch,
         freeBytes: @escaping @Sendable (URL) -> Int64?) {
        self.folder = folder
        self.models = models
        self.defaults = defaults
        self.fetch = fetch
        self.freeBytes = freeBytes
        for model in models where isReady(model) { states[model.id] = .ready }
    }

    /// Application Support's `Visor/SpeechModels`: where a model is without
    /// a placed folder (iOS), and where a Mac's were before 0.89
    /// (`takeModels(from:)` moves them).
    public nonisolated static var defaultFolder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("Visor/SpeechModels", isDirectory: true)
    }

    public func state(of model: SpeechModel) -> State { states[model.id] ?? .absent }

    /// The models checked and kept in `old` (where they were before this
    /// folder), moved here, each with its marker, unless one is here
    /// already; `old` removed once nothing else is in it. Once, at the app's
    /// start: nothing is downloaded again.
    public func takeModels(from old: URL) async {
        guard old.standardizedFileURL != folder.standardizedFileURL, FileManager.default.fileExists(atPath: old.path) else { return }
        let moving = models.filter { state(of: $0) != .ready && downloads[$0.id] == nil }
        let folder = self.folder
        let moved = await Task.detached { () -> [String] in
            var moved: [String] = []
            let files = FileManager.default
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            for model in moving {
                let file = old.appendingPathComponent(model.fileName), marker = old.appendingPathComponent(model.fileName + ".checked")
                guard files.fileExists(atPath: file.path), files.fileExists(atPath: marker.path) else { continue }
                let to = folder.appendingPathComponent(model.fileName), toMarker = folder.appendingPathComponent(model.fileName + ".checked")
                try? files.removeItem(at: to)
                try? files.removeItem(at: toMarker)
                guard (try? files.moveItem(at: file, to: to)) != nil, (try? files.moveItem(at: marker, to: toMarker)) != nil else { continue }
                moved.append(model.id)
            }
            if (try? files.contentsOfDirectory(atPath: old.path))?.isEmpty == true { try? files.removeItem(at: old) }
            return moved
        }.value
        for model in models where moved.contains(model.id) && isReady(model) { states[model.id] = .ready }
    }

    /// The model's file, if it's here and checked.
    public func file(of model: SpeechModel) -> URL? {
        state(of: model) == .ready ? location(of: model) : nil
    }

    func location(of model: SpeechModel) -> URL { folder.appendingPathComponent(model.fileName) }
    func marker(of model: SpeechModel) -> URL { folder.appendingPathComponent(model.fileName + ".checked") }

    /// Here and checked before: its size as pinned, and its marker naming its pin.
    private func isReady(_ model: SpeechModel) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: location(of: model).path)[.size] as? NSNumber)?.int64Value
        let marked = (try? String(contentsOf: marker(of: model), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return size == model.size && marked == model.sha256
    }

    /// Why `model` can't be downloaded here now (no room), or nil.
    public func roomProblem(for model: SpeechModel) -> String? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let free = freeBytes(folder) else { return nil }
        // Room for the file and a tenth more, so the device isn't left full.
        let needed = model.size + model.size / 10
        guard free < needed else { return nil }
        return "There's room for \(Self.megabytes(free)) MB here, and the model needs \(Self.megabytes(needed))."
    }

    /// Downloads `model`, unless it's here or already on its way. Its state
    /// says how it goes; a download that isn't the pinned file is deleted and
    /// said.
    public func download(_ model: SpeechModel) {
        guard state(of: model) != .ready, downloads[model.id] == nil else { return }
        if let problem = roomProblem(for: model) {
            states[model.id] = .failed(problem)
            return
        }
        states[model.id] = .downloading(fraction: 0)
        let fetch = self.fetch, destination = location(of: model), marker = marker(of: model), folder = self.folder
        downloads[model.id] = Task { [weak self] in
            let work = Task.detached { () -> Result<Void, Error> in
                do {
                    let fetched = try await fetch(model.download) { fraction in
                        Task { @MainActor in self?.progressed(model, fraction) }
                    }
                    try Task.checkCancellation()
                    try SpeechModelCheck.verify(fetched, as: model)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: fetched, to: destination)
                    Self.excludeFromBackup(destination)
                    try Data((model.sha256 + "\n").utf8).write(to: marker)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }
            // A cancel reaches the download itself, off the main actor.
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            self?.finished(model, result)
        }
    }

    private func progressed(_ model: SpeechModel, _ fraction: Double) {
        guard case .downloading = state(of: model) else { return }
        states[model.id] = .downloading(fraction: min(1, max(0, fraction)))
    }

    private func finished(_ model: SpeechModel, _ result: Result<Void, Error>) {
        downloads[model.id] = nil
        switch result {
        case .success:
            states[model.id] = .ready
        case .failure(let error) where error is CancellationError:
            states[model.id] = .absent
        case .failure(let error):
            states[model.id] = .failed("The \(model.title) model couldn't be downloaded: \(error)")
        }
    }

    /// Stops a download on its way; nothing of it is kept.
    public func cancel(_ model: SpeechModel) {
        downloads[model.id]?.cancel()
        downloads[model.id] = nil
        if case .downloading = state(of: model) { states[model.id] = .absent }
    }

    /// Takes `model` off this device.
    public func delete(_ model: SpeechModel) {
        cancel(model)
        try? FileManager.default.removeItem(at: location(of: model))
        try? FileManager.default.removeItem(at: marker(of: model))
        states[model.id] = .absent
    }

    // MARK: The system's parts

    nonisolated static func megabytes(_ bytes: Int64) -> Int64 { bytes / 1_000_000 }

    /// Kept out of iCloud and device backups, where the system has them.
    nonisolated static func excludeFromBackup(_ file: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = file
        try? file.setResourceValues(values)
    }

    /// The free bytes of the volume `folder` is on, or nil when it can't be said.
    public nonisolated static func freeBytes(_ folder: URL) -> Int64? {
        (try? FileManager.default.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? NSNumber)?.int64Value
    }

    /// URLSession's download, with its progress.
    public nonisolated static let urlSessionFetch: Fetch = { url, progress in
        try await ProgressDownload(url: url, progress: progress).run()
    }
}

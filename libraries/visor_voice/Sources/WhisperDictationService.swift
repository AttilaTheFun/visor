// Voice input on the device (docs/voice-input.md): the composer's
// push-to-talk, heard by the host's microphone, transcribed by whisper.cpp
// (VisorSpeech) with the model the person chose (SpeechModelStore), the first
// time after they download it. The whole clip is transcribed once they stop.
// The model is loaded once and kept; a clip waits for its start (the
// microphone's permission, the model's load) before it's read.

import Foundation
import Observation
import VisorServices
import VisorSpeech
import VisorSpeechModels

@MainActor @Observable
public final class WhisperDictationService: VisorDictationService {
    private let microphone: any VisorMicrophone
    private let models: SpeechModelStore
    /// The session's own words for whisper's prompt (its repository, title, names), asked at each start.
    @ObservationIgnored public var vocabulary: @MainActor () -> String? = { nil }
    public private(set) var level: Double = 0
    @ObservationIgnored private let heard = HeardSamples()
    @ObservationIgnored private var starting: Task<Void, Error>?
    @ObservationIgnored private var loaded: (model: SpeechModel, transcriber: WhisperTranscriber)?
    @ObservationIgnored private var prompt: String?

    /// `models`: the device's (SpeechModelStore.shared) unless given.
    public init(microphone: any VisorMicrophone, models: SpeechModelStore? = nil) {
        self.microphone = microphone
        self.models = models ?? .shared
    }

    public var readiness: VisorDictationReadiness {
        let model = models.chosen
        switch models.state(of: model) {
        case .ready: return .ready
        case .absent: return .needsDownload
        case .downloading(let fraction): return .downloading(fraction: fraction)
        case .failed(let why): return .unavailable(why)
        }
    }

    public var downloads: [VisorDictationDownload] {
        // The chosen one first: the one Settings › Voice names.
        let chosen = models.chosen
        return ([chosen] + SpeechModel.offered.filter { $0 != chosen }).map { model in
            VisorDictationDownload(id: model.id, title: model.title, detail: Self.detail(model))
        }
    }

    static func detail(_ model: SpeechModel) -> String {
        let size = "\(model.size / 1_000_000) MB"
        return model == .accurate ? "\(size), best for code and names" : "\(size), quicker on older devices"
    }

    public func download(_ id: String) {
        guard let model = SpeechModel.named(id), SpeechModel.offered.contains(model) else { return }
        models.chosen = model
        models.download(model)
    }

    public func start() async throws {
        let model = models.chosen
        guard let file = models.file(of: model) else { throw VisorDictationRefused("The speech model isn't on this device yet.") }
        heard.clear()
        prompt = vocabulary()
        let microphone = self.microphone, heard = self.heard
        let task = Task { @MainActor [weak self] in
            try await microphone.start(heard: { samples in heard.append(samples) }, level: { [weak self] value in self?.level = value })
            // The model, loaded while the person speaks (about a second, once).
            if let self, self.loaded?.model != model {
                let path = file.path
                let transcriber = try await Task.detached { try WhisperTranscriber(modelPath: path) }.value
                self.loaded = (model, transcriber)
            }
        }
        starting = task
        try await task.value
    }

    public func finish() async throws -> VisorDictationResult {
        defer { starting = nil }
        try await starting?.value
        microphone.stop()
        level = 0
        let samples = heard.take()
        guard let transcriber = loaded?.transcriber else { throw VisorDictationRefused("The speech model isn't loaded.") }
        // Less than a quarter second is a tap with nothing said.
        guard samples.count >= WhisperTranscriber.sampleRate / 4 else { return VisorDictationResult(text: "", original: "") }
        let text = try await transcriber.transcribe(samples, prompt: prompt)
        return VisorDictationResult(text: text, original: text)
    }

    public func cancel() {
        starting?.cancel()
        starting = nil
        microphone.stop()
        level = 0
        heard.clear()
    }
}

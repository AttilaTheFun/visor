/// Speech into a message (docs/voice-input.md): push-to-talk in the composer,
/// transcribed on the device once the person stops. The host installs one
/// where it has a microphone and voice input's model runs (iPhone, iPad and
/// Mac; Android once its microphone is bridged); without one, the composer
/// shows no microphone. An `@Observable` implementation redraws the composer
/// as `readiness` and `level` change.
@MainActor
public protocol VisorDictationService: AnyObject {
    /// What the microphone can do now.
    var readiness: VisorDictationReadiness { get }
    /// How loud what's heard is while listening, 0…1.
    var level: Double { get }
    /// What can be downloaded so it can listen, the suggested one first.
    var downloads: [VisorDictationDownload] { get }
    /// Downloads the one named `id`.
    func download(_ id: String)
    /// Starts listening. Throws `VisorDictationRefused` when it can't.
    func start() async throws
    /// Stops listening and transcribes what was heard.
    func finish() async throws -> VisorDictationResult
    /// Stops listening and drops what was heard.
    func cancel()
}

/// The device's microphone as voice input hears it: 16 kHz mono samples,
/// -1…1, handed over as they come (any thread), and how loud they are (0…1,
/// on the main actor) for the composer's meter. The host's: AVAudioEngine on
/// Apple's (NativeVisorMicrophone).
@MainActor
public protocol VisorMicrophone: AnyObject {
    /// Starts hearing. Throws `VisorDictationRefused` when refused (no
    /// permission, no microphone).
    func start(heard: @escaping @Sendable ([Float]) -> Void, level: @escaping @MainActor @Sendable (Double) -> Void) async throws
    /// Stops hearing.
    func stop()
}

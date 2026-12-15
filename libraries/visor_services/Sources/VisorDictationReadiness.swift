/// What voice input can do now (VisorDictationService).
public enum VisorDictationReadiness: Equatable, Sendable {
    case ready
    /// Its model isn't on this device: the microphone offers the downloads.
    case needsDownload
    /// Its model is downloading, this far (0…1).
    case downloading(fraction: Double)
    /// It can't listen here, and why: a failed download, no room.
    case unavailable(String)
}

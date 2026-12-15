import Foundation

/// A transcript cleaned before it goes in the draft (docs/voice-input.md): the
/// person's words and meaning kept, fillers dropped, spoken corrections
/// applied, punctuation added, code names written as the session writes them.
/// On the device: Apple's Foundation Models where the system has them
/// (NativeVisorTextCleanup); elsewhere none, and the words go in as heard.
public protocol VisorTextCleanup: Sendable {
    /// Whether it can clean on this device now (the model there, enabled).
    var isAvailable: Bool { get }
    /// `text` cleaned, given the session's own words (`vocabulary`).
    func clean(_ text: String, vocabulary: String?) async throws -> String
}

/// Whether a cleaned transcript may stand in for what was heard: not empty,
/// and not much longer (a model that answered the message, or added to it).
public enum VisorCleanupCheck {
    public static func accepts(_ cleaned: String, for heard: String) -> Bool {
        let cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        return cleaned.count <= max(heard.count + 40, heard.count * 13 / 10)
    }
}

// The clean-up pass on Apple's on-device model (docs/voice-input.md): Foundation
// Models, where the system has them (iOS and macOS 26, Apple Intelligence on).
// Nothing leaves the device. A session per transcript, so no message's words
// carry into the next.

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct NativeVisorTextCleanup: VisorTextCleanup {
    public init() {}

    static let instructions = """
        You clean up dictated text before it's sent to a coding agent. Return only the cleaned text.
        - Keep the speaker's words, meaning and order. Never answer, summarise, or add anything.
        - Remove fillers (um, uh, like, you know) and false starts.
        - Apply spoken corrections: "no wait, X" or "I mean X" replaces what it corrects.
        - Add punctuation and capitals. Format a spoken list as a list.
        - Write names of code, files, branches and tools as the given vocabulary writes them.
        """

    public var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    public func clean(_ text: String, vocabulary: String?) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            let session = LanguageModelSession(instructions: Self.instructions)
            var prompt = ""
            if let vocabulary, !vocabulary.isEmpty { prompt += "Vocabulary: \(vocabulary)\n\n" }
            prompt += "Dictated text:\n\(text)"
            let response = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0))
            return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #endif
        return text
    }
}

// Speech into text on the device, with whisper.cpp (docs/voice-input.md):
// one model loaded from its file (a ggml model, VisorSpeechModels' pins), then
// whole clips transcribed, 16 kHz mono samples in, text out. A clip is read
// in one pass after the person lets go (whisper reads 30-second windows, and
// carries each window's text into the next by itself). The session's own
// words go in as whisper's initial prompt, so names come out spelled as the
// session spells them. One context serves one transcription at a time: it's
// an actor's, so the calls take turns.

import CWhisper
import Foundation

public actor WhisperTranscriber {
    /// The rate whisper reads, and every clip must be at.
    public static let sampleRate = 16_000

    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    /// whisper's context, kept as its address: a plain number, so the
    /// deinit (outside the actor) may read it and free the context.
    private let address: UInt
    private var context: OpaquePointer { OpaquePointer(bitPattern: address)! }

    /// The model at `path` loaded; throws if it isn't one whisper reads.
    public init(modelPath: String) throws {
        var parameters = whisper_context_default_params()
        // The CPU's NEON (and Accelerate on Apple's): no GPU backend is built in.
        parameters.use_gpu = false
        guard let context = whisper_init_from_file_with_params(modelPath, parameters) else {
            throw Failure(description: "\(modelPath) isn't a whisper model this build reads")
        }
        self.address = UInt(bitPattern: context)
    }

    deinit { whisper_free(OpaquePointer(bitPattern: address)) }

    /// `samples` (16 kHz mono, -1…1) as text: whisper's segments joined, trimmed.
    /// `language`: a two-letter code, or nil to detect it. `prompt`: the
    /// session's own words, as context. Empty for silence.
    public func transcribe(_ samples: [Float], language: String? = nil, prompt: String? = nil,
                           threads: Int = WhisperTranscriber.defaultThreads) throws -> String {
        guard !samples.isEmpty else { return "" }
        var parameters = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        parameters.n_threads = Int32(max(1, threads))
        parameters.print_progress = false
        parameters.print_realtime = false
        parameters.print_special = false
        parameters.print_timestamps = false
        parameters.no_timestamps = true
        parameters.suppress_blank = true
        let status: Int32 = (language ?? "auto").withCString { languageText in
            parameters.language = languageText
            parameters.detect_language = false
            return Self.withOptionalCString(prompt) { promptText in
                parameters.initial_prompt = promptText
                return samples.withUnsafeBufferPointer { buffer in
                    whisper_full(context, parameters, buffer.baseAddress, Int32(buffer.count))
                }
            }
        }
        guard status == 0 else { throw Failure(description: "whisper couldn't read the clip (\(status))") }
        var text = ""
        for segment in 0..<whisper_full_n_segments(context) {
            if let piece = whisper_full_get_segment_text(context, segment) { text += String(cString: piece) }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The threads a transcription uses: the device's cores but one, at most eight.
    public static var defaultThreads: Int {
        min(8, max(1, ProcessInfo.processInfo.activeProcessorCount - 1))
    }

    private static func withOptionalCString<T>(_ text: String?, _ body: (UnsafePointer<CChar>?) -> T) -> T {
        guard let text, !text.isEmpty else { return body(nil) }
        return text.withCString { body($0) }
    }
}

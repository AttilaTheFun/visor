// Speech into text with whisper.cpp, end to end on Linux: whisper's tiny model
// (its pinned file, @whisper_tiny_model) reads whisper's own sample, a spoken
// sentence, and the words come out; silence comes out empty; a file that
// isn't a model is refused. And the clip's samples: 16-bit PCM and WAV read,
// another rate resampled to 16 kHz.

import Foundation
import Testing
@testable import VisorSpeech

@Suite struct WhisperTranscriberTests {
    private static func runfile(_ name: String) throws -> URL {
        let roots = [ProcessInfo.processInfo.environment["TEST_SRCDIR"], ProcessInfo.processInfo.environment["RUNFILES_DIR"]].compactMap { $0 }
        for root in roots {
            let found = FileManager.default.enumerator(atPath: root)?.compactMap { $0 as? String }.first { $0.hasSuffix(name) }
            if let found { return URL(fileURLWithPath: root).appendingPathComponent(found) }
        }
        throw WhisperTranscriber.Failure(description: "\(name) isn't among the test's runfiles")
    }

    @Test func aSpokenSentenceComesOutAsItsWords() async throws {
        let model = try Self.runfile("ggml-tiny.bin")
        let wav = try Data(contentsOf: try Self.runfile("samples/jfk.wav"))
        let samples = try #require(PCMClip.samples(wav: wav))
        #expect(samples.count > WhisperTranscriber.sampleRate * 10, "about 11 seconds")
        let transcriber = try WhisperTranscriber(modelPath: model.path)
        let started = Date()
        let text = try await transcriber.transcribe(samples, language: "en")
        let words = text.lowercased().filter { $0.isLetter || $0 == " " }
        #expect(words.contains("ask not what your country can do for you"), "\(text)")
        print("tiny: \(samples.count / WhisperTranscriber.sampleRate) s of speech in \(Date().timeIntervalSince(started)) s")
        let silence = try await transcriber.transcribe([Float](repeating: 0, count: WhisperTranscriber.sampleRate))
        #expect(silence.count < 20, "silence: little or nothing")
        let none = try await transcriber.transcribe([])
        #expect(none == "")
    }

    @Test func aFileThatIsntAModelIsRefused() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("not-a-model-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("not a model".utf8).write(to: file)
        #expect(throws: WhisperTranscriber.Failure.self) { try WhisperTranscriber(modelPath: file.path) }
    }

    @Test func samplesAreReadAndResampled() {
        let pcm = Data([0x00, 0x00, 0xFF, 0x7F, 0x00, 0x80])
        #expect(PCMClip.samples(int16: pcm) == [0, Float(32_767) / 32_768, -1])
        let second = [Float](repeating: 0.5, count: 48_000)
        let resampled = PCMClip.resampled(second, from: 48_000)
        #expect(resampled.count == 16_000 && resampled.allSatisfy { $0 == 0.5 })
        #expect(PCMClip.resampled([1, 2], from: 16_000) == [1, 2])
    }
}

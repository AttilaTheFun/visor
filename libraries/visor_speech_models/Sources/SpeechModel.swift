// The speech models Visor's voice input downloads (docs/voice-input.md):
// whisper.cpp's ggml files, each pinned by its size and SHA-256. The release
// job (tools/speech_models, the speech-models workflow) fetches them from
// Hugging Face's ggerganov/whisper.cpp at a pinned commit and attaches them to
// this repository's `speech-models-1` release; the app downloads them from
// there, and checks each against the same pins before using it. The weights
// are MIT-licensed (OpenAI's Whisper), so they may be redistributed.

import Foundation

public struct SpeechModel: Equatable, Hashable, Sendable, Identifiable {
    /// `accurate`, `fast` or `tiny`.
    public let id: String
    /// As Settings › Voice and the first-use alert say it.
    public let title: String
    /// The ggml file's name, the same upstream and in the release.
    public let fileName: String
    /// Its size in bytes.
    public let size: Int64
    /// Its SHA-256, lower-case hex.
    public let sha256: String

    /// The Hugging Face commit the models are fetched at.
    public static let upstreamCommit = "5359861c739e955e79d9a303bcbc70fb988958b1"
    /// The release they're attached to, in this repository.
    public static let releaseTag = "speech-models-1"
    public static let repository = "AttilaTheFun/visor"

    /// Where the release job fetches it.
    public var upstream: URL {
        URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/\(Self.upstreamCommit)/\(fileName)")!
    }

    /// Where the app downloads it.
    public var download: URL {
        URL(string: "https://github.com/\(Self.repository)/releases/download/\(Self.releaseTag)/\(fileName)")!
    }

    /// large-v3-turbo, quantized to q5_0: the default.
    public static let accurate = SpeechModel(id: "accurate", title: "Accurate", fileName: "ggml-large-v3-turbo-q5_0.bin",
                                             size: 574_041_195,
                                             sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2")
    /// small, quantized to q5_1.
    public static let fast = SpeechModel(id: "fast", title: "Fast", fileName: "ggml-small-q5_1.bin",
                                         size: 190_085_487,
                                         sha256: "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb")
    /// tiny: the tests', never offered.
    public static let tiny = SpeechModel(id: "tiny", title: "Tiny", fileName: "ggml-tiny.bin",
                                         size: 77_691_713,
                                         sha256: "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21")

    /// Every model the release carries.
    public static let all: [SpeechModel] = [accurate, fast, tiny]
    /// The ones a person chooses between.
    public static let offered: [SpeechModel] = [accurate, fast]

    public static func named(_ id: String) -> SpeechModel? { all.first { $0.id == id } }
}

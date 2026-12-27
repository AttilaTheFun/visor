// The speech-models release's files (docs/voice-input.md), run by hand
// when the models change (BUILD.bazel has the steps):
//
//   bazel run //tools/speech_models -- fetch --into <dir>
//       each pinned model fetched from Hugging Face at the pinned commit into
//       <dir>, checked against its size and SHA-256; one already there and
//       right is kept. Exits 1 on any that isn't right.
//   bazel run //tools/speech_models -- notes
//       the release's notes, each model with its size and SHA-256.

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Foundation
import VisorSpeechModels

@main
enum SpeechModelsTool {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments.first {
        case "fetch":
            guard arguments.count == 3, arguments[1] == "--into" else { return usage() }
            exit(await fetch(into: URL(fileURLWithPath: arguments[2], isDirectory: true)) ? 0 : 1)
        case "notes":
            print(notes())
        default:
            usage()
        }
    }

    static func usage() {
        FileHandle.standardError.write(Data("usage: speech_models fetch --into <dir> | notes\n".utf8))
        exit(2)
    }

    /// Each model into `folder`, checked. Whether all are right.
    static func fetch(into folder: URL) async -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var allRight = true
        for model in SpeechModel.all {
            let file = folder.appendingPathComponent(model.fileName)
            if (try? SpeechModelCheck.verify(file, as: model)) != nil {
                print("\(model.fileName): already here, right")
                continue
            }
            do {
                let fetched = try await download(model.upstream)
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: fetched, to: file)
                try SpeechModelCheck.verify(file, as: model)
                print("\(model.fileName): \(model.size) bytes, SHA-256 \(model.sha256)")
            } catch {
                try? FileManager.default.removeItem(at: file)
                FileHandle.standardError.write(Data("\(model.fileName): \(error)\n".utf8))
                allRight = false
            }
        }
        return allRight
    }

    /// `url` downloaded to a temporary file of our own.
    static func download(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { done in
            let task = URLSession.shared.downloadTask(with: url) { location, response, error in
                if let error { return done.resume(throwing: error) }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200, let location else {
                    return done.resume(throwing: Refused(description: "\(url.host ?? "") answered \(status)"))
                }
                // Moved out before the handler returns: the session deletes its own file then.
                let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                do {
                    try FileManager.default.moveItem(at: location, to: kept)
                    done.resume(returning: kept)
                } catch {
                    done.resume(throwing: error)
                }
            }
            task.resume()
        }
    }

    struct Refused: Error, CustomStringConvertible {
        let description: String
    }

    /// The release's notes.
    static func notes() -> String {
        var lines = [
            "Voice input's speech models (docs/voice-input.md): whisper.cpp's ggml files, from Hugging Face's "
                + "ggerganov/whisper.cpp at \(SpeechModel.upstreamCommit), MIT-licensed. Visor downloads them on first "
                + "use and checks each against these pins.",
            "",
            "| Model | File | Bytes | SHA-256 |",
            "| --- | --- | --- | --- |",
        ]
        for model in SpeechModel.all {
            lines.append("| \(model.title) | `\(model.fileName)` | \(model.size) | `\(model.sha256)` |")
        }
        return lines.joined(separator: "\n")
    }
}

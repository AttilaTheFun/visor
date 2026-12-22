// Codex's files for a session's move (FolderMove): each thread's rollout
// (`<Codex's folder>/sessions/<year>/<month>/<day>/rollout-<time>-<id>.jsonl`)
// begins with its session's meta, whose `cwd` is the folder it ran in. The
// moved session's is given the new folder there; the rest of it is
// history, as it was.

import Foundation

extension FolderMove {
    var codexSessions: URL { codex.appendingPathComponent("sessions", isDirectory: true) }

    /// The rollout of the Codex thread `id` (its name ends in the id).
    func codexRollout(for id: String) -> URL? {
        guard let walker = FileManager.default.enumerator(at: codexSessions, includingPropertiesForKeys: nil) else { return nil }
        var found: [URL] = []
        for case let file as URL in walker where file.lastPathComponent.hasPrefix("rollout-") && file.pathExtension == "jsonl"
            && file.deletingPathExtension().lastPathComponent.hasSuffix(id) {
            found.append(file)
        }
        return found.min { $0.path < $1.path }
    }

    /// A rollout's session meta given `folder`; the lines after it as they
    /// were.
    func rewriteRollout(_ file: URL, folder: String) throws {
        let text = try String(contentsOf: file, encoding: .utf8)
        let end = text.firstIndex(of: "\n") ?? text.endIndex
        guard var meta = Self.object(text[..<end]), var payload = meta["payload"] as? [String: Any] else { return }
        payload["cwd"] = folder
        meta["payload"] = payload
        let line = String(decoding: try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        try (line + text[end...]).write(to: file, atomically: true, encoding: .utf8)
    }

    static func firstLine(_ file: URL) -> Substring {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        var bytes = Data()
        while let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty {
            if let newline = chunk.firstIndex(of: 0x0A) {
                bytes.append(chunk[chunk.startIndex..<newline])
                break
            }
            bytes.append(chunk)
        }
        return Substring(String(decoding: bytes, as: UTF8.self))
    }

    /// A session meta line's folder.
    static func metaFolder(_ line: Substring) -> String? {
        guard let object = object(line), object["type"] as? String == "session_meta",
              let payload = object["payload"] as? [String: Any] else { return nil }
        return payload["cwd"] as? String
    }
}

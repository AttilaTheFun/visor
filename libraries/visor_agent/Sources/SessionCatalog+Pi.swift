// pi's own store: one JSONL per session under
// ~/.pi/agent/sessions/--<cwd, its / and \ and : as -->/ (<stamp>_<id>.jsonl).
// Its header records the folder the session began in, and `--session-id`
// loads it by its id from that folder alone: from any other it makes a new
// session, empty, with the same id (measured). So after a folder is renamed
// the session is copied into the folder the new name says, with that folder
// in its header.

import ClaudeTranscript
import Foundation
import VisorProtocol
import VisorSystem

extension SessionCatalog {
    /// pi's folder: $PI_CODING_AGENT_DIR when it is set (as pi reads it,
    /// and the agents this server starts inherit it), else ~/.pi/agent.
    static func piRoot(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["PI_CODING_AGENT_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return home.appendingPathComponent(".pi/agent", isDirectory: true)
    }

    /// Where a session's file lives, under the agent's folder.
    private static func piSessions(_ root: URL? = nil) -> URL {
        (root ?? piRoot()).appendingPathComponent("sessions", isDirectory: true)
    }

    /// pi's name for the folder a session began in: its real path with
    /// `/`, `\` and `:` as `-` and the leading separator dropped, between
    /// `--`s (`/Users/tcaner/Dev` → `--Users-tcaner-Dev--`). Every other
    /// character stays as it is (measured: `/tmp/pi-probe.dot_x/y z` is
    /// `--private-tmp-pi-probe.dot_x-y z--`), unlike Claude's, which keeps
    /// letters and digits alone.
    static func piProjectDirectoryName(for cwd: String) -> String {
        var name = ClaudeSessionFiles.realPath((cwd as NSString).expandingTildeInPath)
        if name.hasPrefix("/") { name.removeFirst() }
        return "--" + String(name.map { "/\\:".contains($0) ? "-" : $0 }) + "--"
    }

    /// A session's file, by its id: the newest one, since a resume from the
    /// wrong folder leaves a second file with the same id.
    package static func piSession(id: String, in root: URL? = nil) -> URL? {
        guard !id.isEmpty, let enumerator = FileManager.default.enumerator(at: piSessions(root), includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return nil
        }
        var newest: (url: URL, date: Date)?
        for case let file as URL in enumerator where file.lastPathComponent.hasSuffix("_" + id + ".jsonl") {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if newest == nil || date > newest!.date { newest = (file, date) }
        }
        return newest?.url
    }

    /// A session file's name as pi writes it: `<stamp>_<id>.jsonl`.
    static func isPiSessionFile(_ name: String, id: String) -> Bool {
        let suffix = "_" + id + ".jsonl"
        guard name.hasSuffix(suffix), isPiSessionID(id) else { return false }
        // The stamp pi puts first: 2026-12-11T01-33-45-258Z
        let stamp = Array(name.dropLast(suffix.count).utf8)
        guard stamp.count == 24 else { return false }
        for (index, character) in stamp.enumerated() {
            let shaped = switch index {
            case 4, 7, 13, 16, 19: character == UInt8(ascii: "-")
            case 10: character == UInt8(ascii: "T")
            case 23: character == UInt8(ascii: "Z")
            default: (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(character)
            }
            guard shaped else { return false }
        }
        return true
    }

    /// pi's own rule for a session id (letters, numbers, `.`, `_` and `-`,
    /// up to 64): Visor names its sessions as UUIDs, but a person's own pi
    /// session can be named anything pi takes.
    static func isPiSessionID(_ id: String) -> Bool {
        guard (1...64).contains(id.count), let first = id.first, let last = id.last,
              first.isASCII, last.isASCII, first.isLetter || first.isNumber, last.isLetter || last.isNumber else { return false }
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return id.allSatisfy { $0.isASCII && allowed.contains($0) }
    }

    /// The newest sessions pi began in `cwd` (anywhere when empty), by the
    /// folder it keeps them in and the header each one carries.
    static func pi(cwd: String?) -> [ResumableSession] {
        let root = piSessions()
        let folders: [URL]
        if let cwd {
            folders = [root.appendingPathComponent(piProjectDirectoryName(for: cwd), isDirectory: true)]
        } else {
            folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        }
        var files: [(url: URL, date: Date)] = []
        for folder in folders {
            for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where file.pathExtension == "jsonl" {
                let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                files.append((file, date))
            }
        }
        files.sort { $0.date > $1.date }
        var result: [ResumableSession] = []
        for (file, date) in files.prefix(200) {
            guard result.count < 40, let head = firstBytes(of: file) else { continue }
            var id: String?
            var sessionCWD: String?
            var named: String?
            var spoken: String?
            for line in head.split(separator: "\n") {
                guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                if object["type"] as? String == "session" {
                    id = object["id"] as? String
                    sessionCWD = object["cwd"] as? String
                    continue
                }
                // The name the person gave it, wherever it was written.
                if let name = object["name"] as? String, object["type"] as? String == "session_info", !name.isEmpty { named = name }
                guard spoken == nil, let message = object["message"] as? [String: Any],
                      message["role"] as? String == "user" else { continue }
                let text = PiLogParser.text(message["content"])
                if PiLogParser.isContext(text) { continue }
                spoken = text
            }
            guard let id, !id.isEmpty else { continue }
            let title = named ?? spoken ?? "Session \(id.prefix(8))"
            result.append(ResumableSession(id: id, agent: .pi, cwd: sessionCWD ?? cwd ?? "", title: String(title.prefix(80)),
                                           timestamp: date.timeIntervalSince1970))
        }
        return result
    }

    /// A pi conversation, read as the live session reads it, so its rows
    /// have the ids they will keep.
    static func piTranscript(id: String) -> [TranscriptEntry] {
        guard let file = piSession(id: id), let data = try? Data(contentsOf: file) else { return [] }
        return TranscriptAssembler.rows(in: PiLogParser().lines(in: data).compactMap(\.record))
    }

    /// Puts a pi session's history where its folder looks for it: a copy in
    /// that folder whose header records it. The original is not touched, so a
    /// failed write loses nothing; `piSession(id:)` finds the newest of the two.
    @discardableResult
    static func adoptPiHistory(id: String, cwd: String) -> Bool {
        guard !id.isEmpty, !cwd.isEmpty, let elsewhere = piSession(id: id) else { return false }
        let folder = piSessions().appendingPathComponent(piProjectDirectoryName(for: cwd), isDirectory: true)
        let wanted = folder.appendingPathComponent(elsewhere.lastPathComponent, isDirectory: false)
        guard !FileManager.default.fileExists(atPath: wanted.path), let adopted = withHeader(cwd: cwd, of: elsewhere) else { return false }
        let partial = folder.appendingPathComponent("." + elsewhere.lastPathComponent + ".partial", isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try adopted.write(to: partial)
            try FileManager.default.moveItem(at: partial, to: wanted)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            return false
        }
        return true
    }

    /// The session's contents with `cwd` in its header; nil when the file has
    /// no header.
    private static func withHeader(cwd: String, of file: URL) -> Data? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, var header = try? JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any],
              header["type"] as? String == "session" else { return nil }
        header["cwd"] = cwd
        guard let data = try? JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]),
              let written = String(data: data, encoding: .utf8) else { return nil }
        lines[0] = Substring(written)
        return Data(lines.joined(separator: "\n").utf8)
    }

    /// The first 256 KB of a session file as text: enough for the header
    /// and the opening words.
    private static func firstBytes(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 262_144)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

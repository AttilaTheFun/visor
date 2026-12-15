// A downloaded model checked against its pins before it's used: its size, then
// its SHA-256, read a megabyte at a time so a 550 MB file never sits in memory.

import Crypto
import Foundation

public enum SpeechModelCheck {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case unreadable(String)
        case size(expected: Int64, found: Int64)
        case digest(expected: String, found: String)

        public var description: String {
            switch self {
            case .unreadable(let why): "the file can't be read: \(why)"
            case .size(let expected, let found): "\(found) bytes, not the \(expected) pinned"
            case .digest(let expected, let found): "SHA-256 \(found), not the \(expected) pinned"
            }
        }
    }

    /// Throws unless `file` is `model` byte for byte.
    public static func verify(_ file: URL, as model: SpeechModel) throws {
        try verify(file, size: model.size, sha256: model.sha256)
    }

    static func verify(_ file: URL, size: Int64, sha256: String) throws {
        let found: Int64
        do {
            found = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? -1
        } catch {
            throw Failure.unreadable("\(error)")
        }
        guard found == size else { throw Failure.size(expected: size, found: found) }
        let digest = try self.sha256(of: file)
        guard digest == sha256 else { throw Failure.digest(expected: sha256, found: digest) }
    }

    /// The file's SHA-256, lower-case hex.
    public static func sha256(of file: URL) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: file)
        } catch {
            throw Failure.unreadable("\(error)")
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: 1 << 20)
            } catch {
                throw Failure.unreadable("\(error)")
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

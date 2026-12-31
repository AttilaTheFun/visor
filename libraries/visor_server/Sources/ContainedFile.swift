// A plain file copied out of a session's folder, or into it, when a
// container's agent may change that folder at any moment
// (VisorServer+MailFiles). The server runs on the computer itself, where a
// link the agent put there would lead to the computer's own files. So
// nothing is opened by a whole path: the share's own folder is opened, then
// each folder by its name in the one before it, never through a link, and
// what is checked is what was opened, not what the path names.
//
// open(2), fstat(2) and the rest come with Foundation (Darwin's, Glibc's).

import Crypto
import Foundation

enum ContainedFile {
    /// A folder in another: `root`, which Visor itself chose, and the names
    /// from there down, which it didn't.
    struct Place: Equatable, Sendable {
        var root: String
        var names: [String]
    }

    struct Refusal: Error, Equatable {
        var why: String
        init(_ why: String) { self.why = why }
    }

    struct Copied: Equatable, Sendable {
        var size: Int
        var sha256: String
    }

    /// The folder in a session's own that files sent to it are saved in.
    static let received = "received"

    static let notPlain = "it isn't a plain file: a folder, a link or the like can't be sent"
    static let changed = "it changed while it was copied: try again once nothing writes to it"
    static let noRoom = "the disk is nearly full"

    /// The file `names` lead to from `place`, copied to `destination`,
    /// which mustn't be there. At most `most` bytes; and `leaving` bytes
    /// stay free there, which `free` tells. `during` is called once the
    /// first of it is copied (a test's).
    static func copy(_ names: [String], in place: Place, to destination: URL, most: Int, leaving: Int, free: Int?,
                     during: () -> Void = {}) throws -> Copied {
        guard let name = names.last, isPlain(name) else { throw Refusal(notPlain) }
        let folder = try opened(Place(root: place.root, names: place.names + names.dropLast()))
        defer { close(folder) }
        // Not waiting for a pipe's writer.
        let source = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard source >= 0 else { throw Refusal(errno == ENOENT ? "there is no such file" : errno == ELOOP ? notPlain : "it couldn't be opened") }
        defer { close(source) }
        let found = try status(of: source)
        guard found.st_mode & S_IFMT == S_IFREG else { throw Refusal(notPlain) }
        guard found.st_nlink == 1 else { throw Refusal("it has more than one name (a hard link): copy it first") }
        let size = Int(found.st_size)
        guard size <= most else { throw Refusal("it is larger than \(most / 1_000_000) MB") }
        guard let free, free - size >= leaving else { throw Refusal(noRoom) }
        let target = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard target >= 0 else { throw Refusal("Visor's copy couldn't be made") }
        defer { close(target) }
        do {
            let copied = try pour(source, into: target, most: size, during: during)
            let after = try status(of: source)
            guard copied.size == size, Int(after.st_size) == size, after.st_nlink == 1 else { throw Refusal(changed) }
            return copied
        } catch {
            unlink(destination.path)
            throw error
        }
    }

    /// `source`, a copy Visor kept, saved as `name` in `received` in
    /// `place`, which is made if it isn't there: a new file, never in place
    /// of one, for its owner alone and not to be run. It must be what
    /// `expected` says, or nothing is left there.
    static func save(_ source: URL, as name: String, in place: Place, expected: Copied, leaving: Int, free: Int?,
                     during: () -> Void = {}) throws {
        guard isPlain(name) else { throw Refusal("its name can't be used") }
        let copy = open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard copy >= 0 else { throw Refusal("Visor's copy isn't there any more") }
        defer { close(copy) }
        guard let free, free - expected.size >= leaving else { throw Refusal(noRoom) }
        let folder = try opened(place)
        defer { close(folder) }
        guard mkdirat(folder, received, 0o700) == 0 || errno == EEXIST else { throw Refusal("the folder \(received) couldn't be made") }
        let notAFolder = Refusal("\(received) in this session's folder isn't a folder of its own: remove what is there first")
        guard let into = down(folder, received) else { throw notAFolder }
        defer { close(into) }
        let target = openat(into, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard target >= 0 else {
            throw Refusal(errno == EEXIST ? "\(received)/\(name) is there already: move it away first" : "it couldn't be written")
        }
        defer { close(target) }
        do {
            guard try pour(copy, into: target, most: expected.size, during: during) == expected else {
                throw Refusal("Visor's copy isn't what was sent")
            }
            guard fchmod(target, 0o600) == 0 else { throw Refusal("it couldn't be written") }
            // Still where the answer will say it is: `received` may have
            // been put elsewhere, and another in its place, meanwhile.
            guard let again = try? opened(place) else { throw notAFolder }
            defer { close(again) }
            guard let now = down(again, received) else { throw notAFolder }
            defer { close(now) }
            let (first, second) = (try status(of: into), try status(of: now))
            guard first.st_dev == second.st_dev, first.st_ino == second.st_ino else { throw notAFolder }
        } catch {
            unlinkat(into, name, 0)
            throw error
        }
    }

    /// `path` as the names from `folder` down; nil when it isn't in it, or
    /// has a `..`. One that isn't whole is taken from `folder`.
    static func names(of path: String, in folder: String) -> [String]? {
        var names = path.split(separator: "/").map(String.init).filter { $0 != "." }
        if path.hasPrefix("/") {
            let above = folder.split(separator: "/").map(String.init)
            guard names.starts(with: above) else { return nil }
            names.removeFirst(above.count)
        }
        return !names.isEmpty && names.allSatisfy(isPlain) ? names : nil
    }

    /// A file's name with nothing but letters, digits, `.`, `-` and `_`, and
    /// at most its last 100 characters, which keeps what it ends in.
    static func cleaned(_ name: String) -> String {
        String(name.unicodeScalars.map { scalar -> Character in
            scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || ".-_".unicodeScalars.contains(scalar))
                ? Character(scalar) : "_"
        }.suffix(100))
    }

    private static func isPlain(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.utf8.contains { $0 == 0 || $0 == UInt8(ascii: "/") }
    }

    /// `place` opened, for the caller to close.
    private static func opened(_ place: Place) throws -> Int32 {
        var folder = open(place.root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { throw Refusal("the session's folder couldn't be opened") }
        for name in place.names {
            let next = isPlain(name) ? down(folder, name) : nil
            close(folder)
            guard let next else { throw Refusal("a folder on the way to it isn't there, or is a link") }
            folder = next
        }
        return folder
    }

    /// The folder `name` in an open one, a link refused.
    private static func down(_ folder: Int32, _ name: String) -> Int32? {
        let next = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        return next >= 0 ? next : nil
    }

    private static func status(of descriptor: Int32) throws -> stat {
        var found = stat()
        guard fstat(descriptor, &found) == 0 else { throw Refusal("it couldn't be read") }
        return found
    }

    /// All of `source` into `target`: how much, and its SHA-256. Refused
    /// past `most`: it grew.
    private static func pour(_ source: Int32, into target: Int32, most: Int, during: () -> Void) throws -> Copied {
        var hasher = SHA256()
        var size = 0
        var piece = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let count = read(source, &piece, piece.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw Refusal("it couldn't be read") }
            if count == 0 { break }
            let first = size == 0
            size += count
            guard size <= most else { throw Refusal(changed) }
            try piece.withUnsafeBytes { bytes in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: bytes[..<count]))
                var written = 0
                while written < count {
                    let wrote = write(target, bytes.baseAddress! + written, count - written)
                    if wrote < 0, errno == EINTR { continue }
                    guard wrote > 0 else { throw Refusal("it couldn't be written") }
                    written += wrote
                }
            }
            if first { during() }
        }
        return Copied(size: size, sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }
}

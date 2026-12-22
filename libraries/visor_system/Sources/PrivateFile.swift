// A file written whole and kept to its owner: made at its mode from its
// first byte (open(2) with O_CREAT and O_EXCL and that mode, beside it, so
// there's no moment at the default 0644 that Data.write(options: .atomic)
// and FileManager.createFile give before a chmod), written, flushed to
// disk, then renamed over the old one, so a reader sees the old file or the
// new one, never part of either.

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum PrivateFile {
    /// A failure, in words for a log: what couldn't be done, and errno's.
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    /// `data` written to `url` with `mode` (0600: its owner's alone), in
    /// place of what was there. The folder must exist.
    public static func save(_ data: Data, to url: URL, mode: mode_t = 0o600) throws {
        let path = url.path
        let temporary = path + ".visor-\(getpid())-\(UInt32.random(in: 0 ... .max))"
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard descriptor >= 0 else { throw failure("\(temporary) couldn't be made") }
        var written = 0
        let wrote: Bool = data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return true }
            while written < bytes.count {
                let count = write(descriptor, base + written, bytes.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                written += count
            }
            return true
        }
        // The mode as asked even under a tighter umask's: open(2) only narrows it.
        guard wrote, fchmod(descriptor, mode) == 0, fsync(descriptor) == 0 else {
            let said = failure("\(temporary) couldn't be written")
            close(descriptor)
            unlink(temporary)
            throw said
        }
        close(descriptor)
        guard rename(temporary, path) == 0 else {
            let said = failure("\(path) couldn't be replaced")
            unlink(temporary)
            throw said
        }
    }

    /// The mode of the file at `url` now (its permission bits), or nil when
    /// there's none: what a file another program owns keeps when rewritten.
    public static func mode(of url: URL) -> mode_t? {
        var status = stat()
        guard stat(url.path, &status) == 0 else { return nil }
        return mode_t(status.st_mode) & 0o777
    }

    private static func failure(_ what: String) -> Failure {
        Failure(description: "\(what): \(String(cString: strerror(errno))) (errno \(errno))")
    }
}

// A package's archive (a gzipped tar) taken apart into a new folder. Only
// what these packages are made of is taken, plain files under `package/`:
// a link, a device, a path that leads elsewhere, an extended header or two
// files of one name, and the whole is refused. Read after its bytes were seen
// to be the ones signed.

import Foundation

enum AgentPackageArchive {
    /// Unpacks `archive` into `folder`, which is there and empty, at most
    /// `limit` bytes of files. On a thread of its own: it's hundreds of MB.
    static func unpack(_ archive: URL, into folder: URL, limit: Int64) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .utility).async {
                done.resume(with: Result { try unpackNow(archive, into: folder, limit: limit) })
            }
        }
    }

    private static func unpackNow(_ archive: URL, into folder: URL, limit: Int64) throws {
        let gzip = Process(), pipe = Pipe()
        gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gzip.arguments = ["-dc"]
        gzip.standardInput = try FileHandle(forReadingFrom: archive)
        gzip.standardOutput = pipe
        gzip.standardError = FileHandle.nullDevice
        try gzip.run()
        defer {
            gzip.terminate()
            try? pipe.fileHandleForReading.close()
            gzip.waitUntilExit()
        }
        try read(pipe.fileHandleForReading, into: folder, limit: limit)
    }

    private static let block = 512

    private static func read(_ input: FileHandle, into folder: URL, limit: Int64) throws {
        var left = limit, buffer = Data()
        func take(_ count: Int) throws -> Data {
            while buffer.count < count {
                guard let more = try input.read(upToCount: 1 << 20), !more.isEmpty else { throw AgentPackageError.brokenArchive }
                buffer.append(more)
            }
            defer { buffer = Data(buffer.dropFirst(count)) }
            return Data(buffer.prefix(count))
        }
        while true {
            let header = [UInt8](try take(block))
            if header.allSatisfy({ $0 == 0 }) { return }
            guard sums(header) else { throw AgentPackageError.brokenArchive }
            let name = try path(header)
            guard header[156] == UInt8(ascii: "0") || header[156] == 0 else { throw AgentPackageError.refusedEntry(name) }
            guard let size = octal(header[124..<136]), let mode = octal(header[100..<108]) else { throw AgentPackageError.brokenArchive }
            left -= size
            guard left >= 0 else { throw AgentPackageError.tooBig }

            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count > 1, parts[0] == "package", name.utf8.allSatisfy({ (0x20..<0x7F).contains($0) && $0 != UInt8(ascii: "\\") }),
                  !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { throw AgentPackageError.refusedEntry(name) }
            let file = parts.dropFirst().reduce(folder) { $0.appendingPathComponent(String($1)) }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !FileManager.default.fileExists(atPath: file.path) else { throw AgentPackageError.refusedEntry(name) }
            try Data().write(to: file, options: .withoutOverwriting)
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            var rest = Int(size)
            while rest > 0 {
                let piece = try take(min(rest, 1 << 20))
                try output.write(contentsOf: piece)
                rest -= piece.count
            }
            _ = try take((block - Int(size) % block) % block)
            // Its bytes on the disk before anything says it's there.
            try output.synchronize()
            try FileManager.default.setAttributes([.posixPermissions: mode & 0o111 != 0 ? 0o755 : 0o644], ofItemAtPath: file.path)
        }
    }

    /// The header's sum of its own bytes, its sum's own taken as spaces.
    private static func sums(_ header: [UInt8]) -> Bool {
        let sum = header.enumerated().reduce(Int64(0)) { $0 + Int64((148..<156).contains($1.offset) ? 0x20 : $1.element) }
        return octal(header[148..<156]) == sum
    }

    private static func path(_ header: [UInt8]) throws -> String {
        func text(_ range: Range<Int>) throws -> String {
            guard let text = String(bytes: header[range].prefix { $0 != 0 }, encoding: .utf8) else { throw AgentPackageError.brokenArchive }
            return text
        }
        let name = try text(0..<100), prefix = header[257..<262].elementsEqual("ustar".utf8) ? try text(345..<500) : ""
        return prefix.isEmpty ? name : prefix + "/" + name
    }

    private static func octal(_ field: ArraySlice<UInt8>) -> Int64? {
        let digits = field.drop { $0 == 0x20 }.prefix { $0 != 0 && $0 != 0x20 }
        guard !digits.isEmpty, digits.count <= 12, digits.allSatisfy({ (48...55).contains($0) }) else { return nil }
        return digits.reduce(0) { $0 * 8 + Int64($1 - 48) }
    }
}

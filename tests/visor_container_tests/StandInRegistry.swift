// A package registry in memory, with a signing key of its own, for
// AgentPackageTests; and the tar archives it publishes, bad ones too.

import Crypto
import Foundation
import Synchronization
@testable import VisorContainerCore

final class StandInRegistry: AgentPackageSource {
    static let address = URL(string: "https://registry.test")!
    static let keyID = "SHA256:stand-in"

    private struct State {
        var answers: [String: Data] = [:]
        var asked: [String] = []
    }

    private let key = P256.Signing.PrivateKey()
    private let state = Mutex(State())

    var keys: [String: String] { [Self.keyID: key.publicKey.derRepresentation.base64EncodedString()] }
    /// The addresses asked for, in order.
    var asked: [String] { state.withLock { $0.asked } }

    func publish(_ package: AgentPackage, _ version: String, _ files: [(String, String, Int)]) {
        publish(package, version, archive: files.reduce(Data()) { $0 + Tar.file("package/" + $1.0, $1.1, $1.2) } + Tar.end)
    }

    func publish(_ package: AgentPackage, _ version: String, archive: Data) {
        let (name, published) = package.published(version)
        let packed = try! Tar.gzip(archive), file = file(version)
        let integrity = "sha512-" + Data(SHA512.hash(data: packed)).base64EncodedString()
        let sig = try! key.signature(for: Data("\(name)@\(published):\(integrity)".utf8)).derRepresentation.base64EncodedString()
        let dist: [String: Any] = ["tarball": file, "integrity": integrity, "unpackedSize": archive.count, "signatures": [["keyid": Self.keyID, "sig": sig]]]
        let about = try! JSONSerialization.data(withJSONObject: ["version": published, "dist": dist])
        let latest = try! JSONSerialization.data(withJSONObject: ["version": version])
        state.withLock {
            $0.answers[file] = packed
            $0.answers[AgentPackage.about(name, published, registry: Self.address).absoluteString] = about
            $0.answers[AgentPackage.about(package.main, "latest", registry: Self.address).absoluteString] = latest
        }
    }

    /// Claude Code's `version` answered with what's said of `other`.
    func answer(_ version: String, as other: String) {
        let about = { AgentPackage.about(AgentPackage.claude.published($0).name, $0, registry: Self.address).absoluteString }
        state.withLock { $0.answers[about(version)] = $0.answers[about(other)] }
    }

    func swapFile(of version: String, for data: Data) { state.withLock { $0.answers[file(version)] = data } }

    private func file(_ version: String) -> String { "\(Self.address)/\(version).tgz" }

    func read(_ url: URL, limit: Int) async throws -> Data {
        try state.withLock {
            $0.asked.append(url.absoluteString)
            guard let data = $0.answers[url.absoluteString] else { throw URLError(.fileDoesNotExist) }
            return data
        }
    }

    func download(_ url: URL, to destination: URL, limit: Int64) async throws {
        try await read(url, limit: Int(limit)).write(to: destination)
    }
}

enum Tar {
    static let end = Data(count: 1024)

    static func file(_ name: String, _ words: String, _ mode: Int, kind: Character = "0", link: String = "") -> Data {
        var header = [UInt8](repeating: 0, count: 512)
        func put(_ text: String, at start: Int) { header.replaceSubrange(start..<(start + text.utf8.count), with: text.utf8) }
        func octal(_ value: Int, _ digits: Int) -> String {
            let text = String(value, radix: 8)
            return String(repeating: "0", count: digits - text.count) + text
        }
        put(name, at: 0)
        put(octal(mode, 7), at: 100)
        put(octal(words.utf8.count, 11), at: 124)
        put(String(kind), at: 156)
        put(link, at: 157)
        put("ustar", at: 257)
        put("00", at: 263)
        put("        ", at: 148)
        put(octal(header.reduce(0) { $0 + Int($1) }, 6) + "\0", at: 148)
        return Data(header) + Data(words.utf8) + Data(count: (512 - words.utf8.count % 512) % 512)
    }

    static func gzip(_ data: Data) throws -> Data {
        let gzip = Process(), output = Pipe()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gzip.arguments = ["-cn", file.path]
        gzip.standardOutput = output
        try gzip.run()
        defer { gzip.waitUntilExit() }
        return output.fileHandleForReading.readDataToEndOfFile()
    }
}

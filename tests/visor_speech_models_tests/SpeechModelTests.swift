// Voice input's speech models: the pins are well formed and point where the
// release and upstream keep them, and a file is taken only when it's the
// pinned one byte for byte.

import Foundation
import Testing
@testable import VisorSpeechModels

@Suite struct SpeechModelTests {
    @Test func thePinsAreWellFormedAndDistinct() {
        #expect(Set(SpeechModel.all.map(\.id)).count == SpeechModel.all.count)
        #expect(Set(SpeechModel.all.map(\.fileName)).count == SpeechModel.all.count)
        for model in SpeechModel.all {
            #expect(model.sha256.count == 64 && model.sha256.allSatisfy { $0.isHexDigit && !$0.isUppercase }, "\(model.id)")
            #expect(model.size > 1_000_000)
            #expect(model.upstream.absoluteString.contains("/resolve/\(SpeechModel.upstreamCommit)/"), "pinned to a commit, never main")
            #expect(model.download.absoluteString == "https://github.com/AttilaTheFun/visor/releases/download/speech-models-1/\(model.fileName)")
        }
        #expect(SpeechModel.offered == [.accurate, .fast], "tiny is the tests' alone")
        #expect(SpeechModel.named("fast") == .fast && SpeechModel.named("huge") == nil)
    }

    @Test func aFileIsTakenOnlyWhenItIsThePinnedOne() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("speech-model-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: file) }
        // Larger than one read, so the digest crosses chunks.
        let bytes = Data((0..<(3 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: file)
        let digest = try SpeechModelCheck.sha256(of: file)
        try SpeechModelCheck.verify(file, size: Int64(bytes.count), sha256: digest)
        #expect(throws: SpeechModelCheck.Failure.size(expected: 1, found: Int64(bytes.count))) {
            try SpeechModelCheck.verify(file, size: 1, sha256: digest)
        }
        let other = String(repeating: "0", count: 64)
        #expect(throws: SpeechModelCheck.Failure.digest(expected: other, found: digest)) {
            try SpeechModelCheck.verify(file, size: Int64(bytes.count), sha256: other)
        }
        #expect(throws: (any Error).self) {
            try SpeechModelCheck.verify(file.appendingPathExtension("missing"), as: .tiny)
        }
    }

    @Test func theDigestIsSHA256() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("speech-model-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        #expect(try SpeechModelCheck.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    /// FIPS 180-4's vectors, fed whole and a byte at a time.
    @Test func theDigestMatchesTheStandardsVectors() {
        func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
        var empty = SHA256Digest()
        #expect(hex(empty.finalize()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let twoBlocks = Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
        var whole = SHA256Digest()
        whole.update(twoBlocks)
        #expect(hex(whole.finalize()) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        var piecewise = SHA256Digest()
        for byte in twoBlocks { piecewise.update([byte]) }
        #expect(hex(piecewise.finalize()) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        var million = SHA256Digest()
        let chunk = [UInt8](repeating: UInt8(ascii: "a"), count: 1000)
        for _ in 0..<1000 { million.update(chunk) }
        #expect(hex(million.finalize()) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }
}

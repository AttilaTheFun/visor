// Bazel set up in a container as it boots (BazelSetup): a trust store its
// Java reads, of the system's own certificates, and the system's bazelrc
// importing what is Visor's.

import Foundation
@testable import VisorMCPBridge
import Testing

struct BazelSetupTests {
    private func folder(_ body: (String) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bazel-setup-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("etc/ssl/certs"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root.path)
    }

    private func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    private static let bundle = """
        # one
        -----BEGIN CERTIFICATE-----
        b25l
        -----END CERTIFICATE-----
        -----BEGIN CERTIFICATE-----
        dHdv
        IQ==
        -----END CERTIFICATE-----
        """

    /// The format's bytes, in full.
    @Test func theStoreIsJavas() {
        let certificates = JavaTrustStore.certificates(in: Self.bundle)
        #expect(certificates == [Data("one".utf8), Data("two!".utf8)])
        let store = JavaTrustStore.store(of: [Data("one".utf8)], date: Date(timeIntervalSince1970: 1))
        let hex = store.map { String(format: "%02x", $0) }.joined()
        // The magic number, version 2, one certificate; it: trusted, "c0", a
        // second past 1970, "X.509", three bytes.
        let expected: [String] = ["feedfeed", "00000002", "00000001", "00000002", "00026330", "00000000000003e8", "0005582e353039", "00000003", "6f6e65"]
        #expect(hex.hasPrefix(expected.joined()))
        // Its SHA-1, as Python's hashlib has it.
        #expect(hex.hasSuffix("62cf14f854292cd35acaf5b9c252135ef777ca6a") && store.count == 62)
    }

    @Test func bazelIsPointedAtItOnce() throws {
        try folder { root in
            try Data(Self.bundle.utf8).write(to: URL(fileURLWithPath: root + "/etc/ssl/certs/ca-certificates.crt"))
            try Data("startup --output_user_root=/var/cache/bazel".utf8).write(to: URL(fileURLWithPath: root + "/etc/bazel.bazelrc"))
            for _ in 1...2 {
                #expect(BazelSetup.run(lines: "build --remote_cache=grpc://cache.example:1", root: root) == nil)
                #expect(text(root + "/etc/bazel.bazelrc") == "startup --output_user_root=/var/cache/bazel\ntry-import /etc/visor/bazelrc\n")
                #expect(text(root + BazelSetup.bazelrc) == """
                    # Made by Visor each time the container starts.
                    startup --host_jvm_args=-Djavax.net.ssl.trustStore=/etc/visor/cacerts.jks
                    build --remote_cache=grpc://cache.example:1

                    """)
            }
            #expect(FileManager.default.fileExists(atPath: root + BazelSetup.trustStore))
            // The lines gone from the settings are gone here.
            #expect(BazelSetup.run(lines: "", root: root) == nil)
            #expect(text(root + BazelSetup.bazelrc)?.contains("remote_cache") == false)
        }
    }

    /// A shared cache's address, say, meant for images that say how their
    /// toolchain is told apart: another image never gets it, and says so.
    @Test func linesThatNeedALineOfTheImagesGoInOnlyWithIt() throws {
        let lines = "build --remote_cache=grpc://cache.example:1", needed = "common --experimental_remote_scrubbing_config=/etc/toolchain.cfg"
        try folder { root in
            let system = URL(fileURLWithPath: root + "/etc/bazel.bazelrc")
            try Data(Self.bundle.utf8).write(to: URL(fileURLWithPath: root + "/etc/ssl/certs/ca-certificates.crt"))
            try Data("# \(needed)\n".utf8).write(to: system)
            #expect(BazelSetup.run(lines: lines, needed: needed, root: root)?.contains("left out") == true, "a comment isn't the line")
            #expect(text(root + BazelSetup.bazelrc)?.contains("remote_cache") == false)
            #expect(text(root + BazelSetup.bazelrc)?.contains("trustStore") == true, "the rest is done")
            #expect(BazelSetup.run(lines: "", needed: needed, root: root) == nil, "nothing left out")
            try Data(" \(needed) \n".utf8).write(to: system)
            #expect(BazelSetup.run(lines: lines, needed: needed, root: root) == nil)
            #expect(text(root + BazelSetup.bazelrc)?.hasSuffix(lines + "\n") == true)
        }
    }

    /// No certificates: said, and Bazel left with its own list, never
    /// pointed at a store that isn't there.
    @Test func withoutCertificatesBazelKeepsItsOwn() throws {
        try folder { root in
            #expect(BazelSetup.run(lines: "build --jobs=4", root: root)?.contains("no certificates") == true)
            #expect(text(root + BazelSetup.bazelrc)?.contains("trustStore") == false)
            #expect(text(root + BazelSetup.bazelrc)?.contains("build --jobs=4") == true)
            #expect(text(root + "/etc/bazel.bazelrc") == "try-import /etc/visor/bazelrc\n")
        }
    }
}

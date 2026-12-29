// What the registry says of one published version, and whether it signed it:
// npm signs "<name>@<version>:<integrity>", the integrity being the package's
// SHA-512, with a key of its own (docs.npmjs.com, "About registry
// signatures"). It says that npm published exactly this file under this name
// and version, not that the maker's own account wasn't taken over.

import Crypto
import Foundation

struct AgentPackageRelease: Decodable, Sendable {
    struct Dist: Decodable, Sendable {
        var tarball: URL
        var integrity: String
        var unpackedSize: Int64?
        var signatures: [Signature]?
    }

    struct Signature: Decodable, Sendable {
        var keyid: String
        var sig: String
    }

    var version: String
    var dist: Dist

    /// The SHA-512 its package must have, once one of `keys` is seen to have
    /// signed it for `name` at `version`: those asked for, never those it
    /// says itself.
    func signedDigest(name: String, version: String, keys: [String: String]) throws -> Data {
        let signed = Data("\(name)@\(version):\(dist.integrity)".utf8)
        let known = (dist.signatures ?? []).filter { keys[$0.keyid] != nil }
        guard !known.isEmpty else { throw AgentPackageError.unknownKey }
        let good = known.contains { said in
            guard let der = keys[said.keyid].flatMap({ Data(base64Encoded: $0) }), let sig = Data(base64Encoded: said.sig),
                  let key = try? P256.Signing.PublicKey(derRepresentation: der),
                  let signature = try? P256.Signing.ECDSASignature(derRepresentation: sig) else { return false }
            return key.isValidSignature(signature, for: signed)
        }
        let method = "sha512-"
        guard good, dist.integrity.hasPrefix(method), let digest = Data(base64Encoded: String(dist.integrity.dropFirst(method.count))),
              digest.count == SHA512.byteCount else { throw AgentPackageError.badSignature }
        return digest
    }

    /// npm's keys for signing packages, by id (registry.npmjs.org/-/npm/v1/keys):
    /// kept here, never asked for, so that whoever answers for the registry
    /// can't bring a key too. A new one of npm's needs a new Visor.
    static let npmKeys = [
        "SHA256:DhQ8wR5APBvFHLF/+Tc+AYvPOdTpcIDqOhxsBHRwC7U":
            "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEY6Ya7W++7aUPzvMTrezH6Ycx3c+HOKYCcNGybJZSCJq/fd7Qa8uuAKtdIkUQtQiEKERhAmE5lMMJhP8OkDOa2g==",
    ]
}

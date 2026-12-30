// SHA-256 of bytes the trial puts in an image, so the guest's `sha256sum` of
// the same file can be checked against it.

import Crypto
import Foundation

enum Hashing {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

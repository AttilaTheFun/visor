import Foundation
import VisorSystem

/// A Java trust store of the certificates in a PEM bundle, written without
/// Java or its keytool, which the containers' image hasn't got: the old JKS
/// format, which every Java reads with no type or password said.
///
/// All integers big-endian: the magic number, version 2 and how many; for
/// each, 2 (a trusted certificate), its alias, a date, its type and its DER;
/// and a SHA-1 of the format's fixed password and words and all of it. That
/// protects nothing, and needn't: the certificates are public.
enum JavaTrustStore {
    /// The certificates in `bundle`, each as DER.
    static func certificates(in bundle: String) -> [Data] {
        bundle.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst().compactMap { block in
            guard let end = block.range(of: "-----END CERTIFICATE-----") else { return nil }
            guard let der = Data(base64Encoded: String(block[..<end.lowerBound].filter { !$0.isWhitespace })), !der.isEmpty else { return nil }
            return der
        }
    }

    /// The store of `certificates`, each dated `date`.
    static func store(of certificates: [Data], date: Date) -> Data {
        var store = Data()
        func put(_ value: some FixedWidthInteger) { withUnsafeBytes(of: value.bigEndian) { store.append(contentsOf: $0) } }
        func put(words: String) {
            put(UInt16(words.utf8.count))
            store.append(contentsOf: words.utf8)
        }
        put(UInt32(0xFEED_FEED))
        put(UInt32(2))
        put(UInt32(certificates.count))
        for (index, certificate) in certificates.enumerated() {
            put(UInt32(2))
            put(words: "c\(index)")
            put(UInt64(max(0, date.timeIntervalSince1970) * 1000))
            put(words: "X.509")
            put(UInt32(certificate.count))
            store.append(certificate)
        }
        let password = Data("changeit".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        return store + SHA1.hash(password + Data("Mighty Aphrodite".utf8) + store)
    }
}

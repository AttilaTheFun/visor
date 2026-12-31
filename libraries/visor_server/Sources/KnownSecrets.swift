// Secrets found by value in a line of a log (LogFilter): as kept, in base64,
// percent-encoded, in hex and escaped as JSON; whole or a part, 12 characters
// of any of them being enough. One shorter than that is found whole, and one
// under 8 only where it stands as a word of its own.

import Foundation

struct KnownSecrets: Sendable {
    /// How much of a secret is enough to know it by.
    static let window = 12

    private struct Window: Hashable {
        let head: UInt64
        let tail: UInt32

        /// A cheap look before the set's.
        var slot: Int { Int(truncatingIfNeeded: (head &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(tail) &* 0xC2B2_AE3D_27D4_EB4F) >> 44) }
    }

    private var windows: Set<Window> = []
    private var slots: [Bool] = []
    private var anywhere: Set<[UInt8]> = []
    private var words: Set<[UInt8]> = []

    init(_ values: [String]) {
        for value in values { for part in Self.parts(value) { add(part) } }
    }

    /// What of a kept value is secret: the lines of a PEM's middle, the texts
    /// inside JSON that look it, what comes after a header's scheme.
    static func parts(_ value: String) -> [String] {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first, first == "{" || first == "[", let json = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) {
            return leaves(json, secret: false)
        }
        let lines = trimmed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("-----") }
        return lines.map { line in
            for scheme in ["bearer ", "basic ", "token "] where line.lowercased().hasPrefix(scheme) {
                return line.dropFirst(scheme.count).trimmingCharacters(in: .whitespaces)
            }
            return line
        }
    }

    private static func leaves(_ json: Any, secret: Bool) -> [String] {
        switch json {
        case let object as [String: Any]:
            object.flatMap { name, value in
                leaves(value, secret: !(value is [String: Any]) && ["key", "token", "hash", "secret", "password"].contains { name.lowercased().contains($0) })
            }
        case let list as [Any]: list.flatMap { leaves($0, secret: secret) }
        case let text as String: secret || LogFilter.isDoubtful(text) ? parts(text) : []
        default: []
        }
    }

    private mutating func add(_ value: String) {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty else { return }
        let short = bytes.count < 8
        for form in [value, Self.escaped(value, slashes: false, ascii: false), Self.escaped(value, slashes: true, ascii: false),
                     Self.escaped(value, slashes: false, ascii: true), Self.escaped(value, slashes: true, ascii: true),
                     // As an address leaves them, and with everything but letters and digits encoded.
                     Self.percent(bytes, "%02X", but: "-._~"), Self.percent(bytes, "%02x", but: "-._~"), Self.percent(bytes, "%02X", but: ""),
                     Self.percent(bytes, "%02x", but: "")] {
            keep(Array(form.utf8), word: short)
        }
        // Encoded with something before it, it begins at any of three places.
        for shift in 0..<3 {
            let encoded = Array((Data(repeating: 0, count: shift) + Data(bytes)).base64EncodedString().utf8.filter { $0 != UInt8(ascii: "=") })
            // The characters another byte before or after has a part in.
            let end = (shift + bytes.count) % 3 == 0 ? encoded.count : encoded.count - 1
            let start = shift == 0 ? 0 : shift + 1
            guard end - start >= 8 || shift == 0 else { continue }
            let whole = shift == 0 && encoded.count < Self.window ? encoded : Array(encoded[start..<end])
            keep(whole, word: whole.count < 8)
            keep(whole.map { $0 == UInt8(ascii: "+") ? UInt8(ascii: "-") : $0 == UInt8(ascii: "/") ? UInt8(ascii: "_") : $0 }, word: whole.count < 8)
        }
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        for form in [hex, hex.uppercased()] { keep(Array(form.utf8), word: hex.utf8.count < 8) }
        if value.allSatisfy(\.isHexDigit) { for form in [value.lowercased(), value.uppercased()] { keep(Array(form.utf8), word: short) } }
    }

    private mutating func keep(_ form: [UInt8], word: Bool) {
        guard form.count >= Self.window else {
            if word { words.insert(form) } else { anywhere.insert(form) }
            return
        }
        if slots.isEmpty { slots = [Bool](repeating: false, count: 1 << 20) }
        for start in 0...(form.count - Self.window) {
            let window = form.withUnsafeBufferPointer { Self.window(in: $0, at: start) }
            slots[window.slot] = true
            windows.insert(window)
        }
    }

    private static func window(in bytes: UnsafeBufferPointer<UInt8>, at start: Int) -> Window {
        var head: UInt64 = 0, tail: UInt32 = 0
        for index in 0..<8 { head = head << 8 | UInt64(bytes[start + index]) }
        for index in 8..<12 { tail = tail << 8 | UInt32(bytes[start + index]) }
        return Window(head: head, tail: tail)
    }

    private static func escaped(_ value: String, slashes: Bool, ascii: Bool) -> String {
        var text = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": text += "\\\""
            case "\\": text += "\\\\"
            case "/" where slashes: text += "\\/"
            case "\t": text += "\\t"
            case _ where scalar.value < 0x20: text += String(format: "\\u%04x", scalar.value)
            case _ where scalar.value > 0x7E && ascii: for unit in String(scalar).utf16 { text += String(format: "\\u%04x", unit) }
            default: text.unicodeScalars.append(scalar)
            }
        }
        return text
    }

    private static func percent(_ bytes: [UInt8], _ format: String, but plain: String) -> String {
        bytes.map { byte in
            LogFilter.isAlphanumeric(byte) || plain.utf8.contains(byte) ? String(UnicodeScalar(byte)) : "%" + String(format: format, byte)
        }.joined()
    }

    /// Every byte of `line` that is one's, or a part's, marked in `marks`.
    func mark(_ line: [UInt8], _ marks: inout [Bool]) {
        line.withUnsafeBufferPointer { bytes in
            if bytes.count >= Self.window, !windows.isEmpty {
                for start in 0...(bytes.count - Self.window) {
                    let window = Self.window(in: bytes, at: start)
                    guard slots[window.slot], windows.contains(window) else { continue }
                    for index in start..<(start + Self.window) { marks[index] = true }
                }
            }
            for (forms, asWord) in [(anywhere, false), (words, true)] {
                for form in forms where form.count <= bytes.count {
                    for start in 0...(bytes.count - form.count) where bytes[start] == form[0] {
                        let end = start + form.count
                        guard form.indices.allSatisfy({ bytes[start + $0] == form[$0] }) else { continue }
                        if asWord, start > 0 && LogFilter.isAlphanumeric(bytes[start - 1]) || end < bytes.count && LogFilter.isAlphanumeric(bytes[end]) { continue }
                        for index in start..<end { marks[index] = true }
                    }
                }
            }
        }
    }
}

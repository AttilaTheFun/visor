// The time a log's line says it was written: ISO 8601 in UTC, as Visor's logs
// begin their lines, or the egress log's `"time"`. Kept as its text to the
// second, which sorts as the time does.

import Foundation

enum LogTime {
    static let length = "2026-12-31T08:12:21".utf8.count

    static func text(_ date: Date) -> String { String(date.formatted(.iso8601).prefix(length)) }

    /// The time `line` begins with.
    static func leading(_ line: ArraySlice<UInt8>) -> String? {
        var start = line.startIndex
        if start < line.endIndex, line[start] == UInt8(ascii: "[") { start += 1 }
        return time(line, at: start)
    }

    /// The time of `line`: the one it begins with, or a JSON line's.
    static func of(_ line: ArraySlice<UInt8>) -> String? {
        if let leading = leading(line) { return leading }
        guard line.first == UInt8(ascii: "{") else { return nil }
        let name = Array("\"time\":\"".utf8)
        var index = line.startIndex
        while index + name.count <= line.endIndex {
            if line[index] == name[0], line[index..<(index + name.count)].elementsEqual(name) { return time(line, at: index + name.count) }
            index += 1
        }
        return nil
    }

    private static func time(_ line: ArraySlice<UInt8>, at start: Int) -> String? {
        guard start + length < line.endIndex else { return nil }
        let text = line[start..<(start + length)]
        for (offset, byte) in text.enumerated() {
            switch offset {
            case 4, 7: guard byte == UInt8(ascii: "-") else { return nil }
            case 10: guard byte == UInt8(ascii: "T") else { return nil }
            case 13, 16: guard byte == UInt8(ascii: ":") else { return nil }
            default: guard byte >= 0x30, byte <= 0x39 else { return nil }
            }
        }
        // Only in UTC: another zone's wouldn't sort with these.
        guard let zone = line[(start + length)...].first(where: { $0 != UInt8(ascii: ".") && !($0 >= 0x30 && $0 <= 0x39) }), zone == UInt8(ascii: "Z")
        else { return nil }
        return String(decoding: text, as: UTF8.self)
    }
}

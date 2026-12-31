// A log read from its files for `visor_logs`: its newest lines between two
// times, cleared of secrets (LogFilter) and only then searched, back to a
// bound so one call can't read all of a log that has grown for months.

import Foundation

struct LogReader: Sendable {
    struct Ask: Equatable, Sendable {
        /// As LogTime has them.
        var since: String?
        var until: String?
        var search: String?
        var lines = 200
    }

    struct Found: Equatable, Sendable {
        var lines: [String] = []
        /// The first line's time, and the last's, of those given.
        var first: String?
        var last: String?
        /// There may be older ones: how far back this looked, where a line said.
        var more = false
        var back: String?
        /// No line said its time, so `since` and `until` weren't used.
        var untimed = false
    }

    static let mostLines = 1000
    static let mostBytes = 256 << 10
    /// How much is read at most: with something to look for, and without.
    static let searched = 16 << 20
    static let newest = 2 << 20
    private static let step = 1 << 20

    let filter: LogFilter

    /// What `ask` finds in `files`, the oldest first.
    func read(_ files: [URL], _ ask: Ask) throws -> Found {
        var found = Found(), bytes = 0, timed = false
        var budget = ask.search == nil && ask.since == nil ? Self.newest : Self.searched
        for file in files.reversed() {
            guard budget > 0 else {
                found.more = true
                break
            }
            let part = try Self.part(of: file, until: ask.until, most: budget)
            budget -= part.bytes.count
            let lines = part.bytes.split(separator: 0x0A, omittingEmptySubsequences: true)
            let held = LogFilter.inPEM(lines)
            var times: [String?] = [], time: String?
            for line in lines {
                time = LogTime.of(line) ?? time
                times.append(time)
            }
            timed = timed || time != nil
            for index in lines.indices.reversed() {
                if let time = times[index] {
                    if let since = ask.since, time < since { continue }
                    if let until = ask.until, time > until { continue }
                }
                let text = held[index] ? LogFilter.left : filter.cleared(lines[index])
                if let search = ask.search, text.range(of: search, options: .caseInsensitive) == nil { continue }
                guard found.lines.count < ask.lines, bytes + text.utf8.count < Self.mostBytes else {
                    found.more = true
                    found.back = found.first
                    return Self.turned(found)
                }
                bytes += text.utf8.count + 1
                found.lines.append(text)
                found.last = found.last ?? times[index]
                found.first = times[index] ?? found.first
            }
            found.back = times.lazy.compactMap { $0 }.first ?? found.back
            // Everything before it is older still.
            if let since = ask.since, let first = times.lazy.compactMap({ $0 }).first, first < since { return Self.turned(found) }
            if !part.whole {
                found.more = true
                break
            }
        }
        found.untimed = !timed && (ask.since != nil || ask.until != nil)
        return Self.turned(found)
    }

    private static func turned(_ found: Found) -> Found {
        var found = found
        found.lines.reverse()
        return found
    }

    /// The last `most` bytes of `file` written by `until`, from the start of
    /// a line; `whole`: from the file's own start.
    private static func part(of file: URL, until: String?, most: Int) throws -> (bytes: [UInt8], whole: Bool) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        func read(_ range: Range<Int>) throws -> [UInt8] {
            try handle.seek(toOffset: UInt64(range.lowerBound))
            var bytes: [UInt8] = []
            while bytes.count < range.count, let next = try handle.read(upToCount: range.count - bytes.count), !next.isEmpty { bytes += next }
            return bytes
        }
        var end = Int(try handle.seekToEnd())
        // Past what's newer than `until`, by the first time each step says.
        while let until, end > step {
            let there = try read((end - step)..<min(end, end - step + (64 << 10)))
            guard let time = there.split(separator: 0x0A).dropFirst().lazy.compactMap({ LogTime.of($0) }).first, time > until else { break }
            end -= step
        }
        let start = max(0, end - most)
        var bytes = try read(start..<end)
        if start > 0 {
            // The line cut at its start.
            let first = bytes.firstIndex(of: 0x0A).map { $0 + 1 } ?? bytes.count
            bytes.removeFirst(first)
        }
        return (bytes, start == 0)
    }
}

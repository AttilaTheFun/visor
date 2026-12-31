// What a log's lines are cleared of before an agent reads them
// (`visor_logs`): the search is made on what's left, never before. In order:
// the secrets Visor keeps, by value (KnownSecrets); what has a credential's
// shape; what stands beside a name that says it's one; the user, query and
// fragment of an address; and any long run of mixed letters and digits that
// isn't known to be harmless. Whatever is unsure goes: a false hit costs a
// word of a line, a miss a secret. A line that isn't text, is too long, or is
// in a PEM block that never ends is left out whole.
//
// Each rule marks bytes of the line as it was written, and what any of them
// marked is replaced at the end, so none sees another's work.

import Foundation

struct LogFilter: Sendable {
    static let taken = "[taken out]"
    static let left = "[line left out]"
    static let longest = 8 << 10

    let secrets: KnownSecrets
    /// Ids that look like secrets and aren't: the sessions' and agents'.
    let ids: Set<String>

    init(secrets: [String], ids: Set<String> = []) {
        self.secrets = KnownSecrets(secrets)
        self.ids = Set(ids.filter { !$0.isEmpty })
    }

    /// `line` as an agent may read it.
    func cleared(_ line: some Collection<UInt8>) -> String {
        guard line.count <= Self.longest, let bytes = Self.plain(line), String(bytes: bytes, encoding: .utf8) != nil else { return Self.left }
        var marks = [Bool](repeating: false, count: bytes.count)
        secrets.mark(bytes, &marks)
        Self.markShapes(bytes, &marks)
        Self.markNamed(bytes, &marks)
        Self.markAddresses(bytes, &marks)
        markDoubtful(bytes, &marks)
        guard marks.contains(true) else { return String(decoding: bytes, as: UTF8.self) }
        var out: [UInt8] = []
        for index in bytes.indices {
            if !marks[index] {
                out.append(bytes[index])
            } else if index == 0 || !marks[index - 1] {
                out += Self.taken.utf8
            }
        }
        // A mark never ends inside a character that isn't ASCII, unless a
        // secret's did.
        return String(decoding: out, as: UTF8.self)
    }

    /// Which of `lines` are left out whole for a PEM block they are in: from
    /// its first line to its last, or, for one with no end, to the next line
    /// that begins with a time, so that one stray line doesn't hide the rest
    /// of a log. A block that another line cut goes on after it: lines of
    /// base64 alone, however short, are left out too until one says more.
    static func inPEM(_ lines: [ArraySlice<UInt8>]) -> [Bool] {
        let begin = Array("-----BEGIN ".utf8), end = Array("-----END ".utf8)
        var held = [Bool](repeating: false, count: lines.count), inside = false, cut = false
        for (index, line) in lines.enumerated() {
            let timed = LogTime.leading(line) != nil
            if inside, timed { (inside, cut) = (false, true) }
            let first = find(begin, in: line), last = find(end, in: line)
            if last != nil, first == nil, !inside {
                // It began before what was read, or another line cut it.
                var before = index - 1
                while before >= 0, !held[before], LogTime.leading(lines[before]) == nil {
                    held[before] = true
                    before -= 1
                }
            }
            if cut, !timed, first == nil, last == nil {
                if isBase64(line) { held[index] = true } else { cut = false }
            }
            if first != nil || last != nil || inside { held[index] = true }
            if first != nil || last != nil { cut = false }
            if let first { inside = last.map { $0 < first } ?? true } else if last != nil { inside = false }
        }
        return held
    }

    private static func isBase64(_ line: ArraySlice<UInt8>) -> Bool {
        line.allSatisfy { isAlphanumeric($0) || "+/=".utf8.contains($0) || $0 == 0x0D }
    }

    // MARK: Bytes

    static func isAlphanumeric(_ byte: UInt8) -> Bool { isDigit(byte) || isUpper(byte) || isLower(byte) }
    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
    private static func isUpper(_ byte: UInt8) -> Bool { byte >= 0x41 && byte <= 0x5A }
    private static func isLower(_ byte: UInt8) -> Bool { byte >= 0x61 && byte <= 0x7A }
    private static func isLowerHex(_ byte: UInt8) -> Bool { isDigit(byte) || byte >= 0x61 && byte <= 0x66 }
    private static func isHex(_ byte: UInt8) -> Bool { isLowerHex(byte) || byte >= 0x41 && byte <= 0x46 }
    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 }
    private static func isQuote(_ byte: UInt8) -> Bool { byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") || byte == UInt8(ascii: "`") }

    private static func find(_ word: [UInt8], in line: ArraySlice<UInt8>, from: Int? = nil) -> Int? {
        var index = from ?? line.startIndex
        while index + word.count <= line.endIndex {
            if line[index] == word[0], line[index..<(index + word.count)].elementsEqual(word) { return index }
            index += 1
        }
        return nil
    }

    private static func lowered(_ bytes: ArraySlice<UInt8>) -> String { String(decoding: bytes.map { isUpper($0) ? $0 + 0x20 : $0 }, as: UTF8.self) }

    private static func mark(_ range: Range<Int>, _ marks: inout [Bool]) { for index in range { marks[index] = true } }

    /// The line without a terminal's colours, which could stand in the
    /// middle of a secret; nil when what's left isn't plain text.
    private static func plain(_ line: some Collection<UInt8>) -> [UInt8]? {
        var bytes = Array(line)
        if bytes.last == 0x0D { bytes.removeLast() }
        guard bytes.contains(where: { $0 < 0x20 && $0 != 0x09 || $0 == 0x7F }) else { return bytes }
        var out: [UInt8] = [], index = 0
        while index < bytes.count {
            if bytes[index] == 0x1B {
                guard index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "[") else { return nil }
                index += 2
                while index < bytes.count, bytes[index] >= 0x20, bytes[index] < 0x40 { index += 1 }
                guard index < bytes.count, bytes[index] >= 0x40, bytes[index] < 0x7F else { return nil }
            } else if bytes[index] < 0x20 && bytes[index] != 0x09 || bytes[index] == 0x7F {
                return nil
            } else {
                out.append(bytes[index])
            }
            index += 1
        }
        return out
    }

    // MARK: 2. A credential's shape

    /// How each begins, and whether only where a word does. `eyJ`: a JWT,
    /// and any other JSON in base64, a connection code too.
    private static let shapes: [(start: [UInt8], atWord: Bool)] = [
        ("ghp_", false), ("gho_", false), ("ghu_", false), ("ghs_", false), ("ghr_", false), ("github_pat_", false), ("sk-", true), ("sk_live_", false),
        ("sk_test_", false), ("rk_live_", false), ("xoxa-", false), ("xoxb-", false), ("xoxe", true), ("xoxp-", false), ("xoxr-", false), ("xoxs-", false),
        ("xapp-", false), ("AIza", false), ("ya29.", false), ("GOCSPX-", false), ("glpat-", false), ("gldt-", false), ("glrt-", false), ("npm_", true),
        ("hf_", true), ("eyJ", false),
    ].map { (Array($0.0.utf8), $0.1) }
    private static let shapesByFirst = Dictionary(grouping: shapes) { $0.start[0] }

    private static func markShapes(_ bytes: [UInt8], _ marks: inout [Bool]) {
        for index in bytes.indices {
            let atWord = index == 0 || !isAlphanumeric(bytes[index - 1])
            for shape in shapesByFirst[bytes[index]] ?? [] where atWord || !shape.atWord {
                guard index + shape.start.count <= bytes.count, bytes[index..<(index + shape.start.count)].elementsEqual(shape.start) else { continue }
                mark(index..<tokenEnd(bytes, from: index + shape.start.count), &marks)
            }
            // A connection code's link.
            if bytes[index] == UInt8(ascii: "v"), index + 8 <= bytes.count, bytes[index..<(index + 8)].elementsEqual("visor://".utf8) {
                mark(index..<wordEnd(bytes, from: index), &marks)
            }
            // An AWS access key's id.
            if atWord, bytes[index] == UInt8(ascii: "A"), index + 16 <= bytes.count, ["AKIA", "ASIA"].contains(String(decoding: bytes[index..<(index + 4)], as: UTF8.self)),
               bytes[index..<(index + 16)].allSatisfy({ isUpper($0) || isDigit($0) }) {
                mark(index..<tokenEnd(bytes, from: index), &marks)
            }
            // A PEM block inside one line.
            if bytes[index] == UInt8(ascii: "-"), index + 11 <= bytes.count, bytes[index..<(index + 11)].elementsEqual("-----BEGIN ".utf8) {
                mark(index..<bytes.count, &marks)
            }
        }
    }

    private static func tokenEnd(_ bytes: [UInt8], from start: Int) -> Int {
        var end = start
        while end < bytes.count, isAlphanumeric(bytes[end]) || "_-.+/=~%:".utf8.contains(bytes[end]) { end += 1 }
        return end
    }

    /// To the next space, or a double quote.
    private static func wordEnd(_ bytes: [UInt8], from start: Int) -> Int {
        var end = start
        while end < bytes.count, !isSpace(bytes[end]), bytes[end] != UInt8(ascii: "\"") { end += 1 }
        return end
    }

    // MARK: 3. The name beside it

    private static let always = ["token", "secret", "password", "passwd", "passphrase", "authorization", "cookie", "credential"]
    private static let mostly = ["key", "code", "signature"]
    private static let harmlessCodes = ["exit", "status", "error"]

    private static func isNameByte(_ byte: UInt8) -> Bool { isAlphanumeric(byte) || "_-.".utf8.contains(byte) }

    private static func markNamed(_ bytes: [UInt8], _ marks: inout [Bool]) {
        var index = 0, before = ""
        while index < bytes.count {
            guard isNameByte(bytes[index]) else {
                // `exit code`, but not `exit: a code`.
                if !isSpace(bytes[index]) { before = "" }
                index += 1
                continue
            }
            let start = index
            while index < bytes.count, isNameByte(bytes[index]) { index += 1 }
            let name = lowered(bytes[start..<index])
            defer { before = name }
            // `Bearer x`, `Basic x`, `token x`.
            if ["bearer", "basic", "token"].contains(name), index < bytes.count {
                var value = index
                while value < bytes.count, isSpace(bytes[value]) { value += 1 }
                if value > index || bytes[index] == UInt8(ascii: "%") || bytes[index] == UInt8(ascii: "+") { mark(value..<wordEnd(bytes, from: value), &marks) }
            }
            let certain = always.contains { name.contains($0) }
            guard certain || mostly.contains(where: { name.contains($0) }) else { continue }
            // `--password x`.
            if certain, name.hasPrefix("-"), index < bytes.count, isSpace(bytes[index]) {
                var value = index
                while value < bytes.count, isSpace(bytes[value]) { value += 1 }
                mark(value..<valueEnd(bytes, from: value, wholeLine: false), &marks)
            }
            guard let value = valueStart(bytes, after: index) else { continue }
            let end = valueEnd(bytes, from: value, wholeLine: name.contains("authorization") || name.contains("cookie"))
            if certain {
                mark(value..<end, &marks)
            } else if !(name.contains("code") && harmlessCodes.contains { name.contains($0) || before.hasSuffix($0) }), looksKept(bytes[value..<end]) {
                mark(value..<end, &marks)
            }
        }
    }

    /// Where the value of the name that ends at `index` begins (its quote,
    /// where it has one): after a `:` or `=`; nil without one.
    private static func valueStart(_ bytes: [UInt8], after index: Int) -> Int? {
        var at = index
        while at < bytes.count, isQuote(bytes[at]) || bytes[at] == UInt8(ascii: "\\") || bytes[at] == UInt8(ascii: "]") { at += 1 }
        while at < bytes.count, isSpace(bytes[at]) { at += 1 }
        guard at < bytes.count, bytes[at] == UInt8(ascii: ":") || bytes[at] == UInt8(ascii: "=") else { return nil }
        while at < bytes.count, bytes[at] == UInt8(ascii: ":") || bytes[at] == UInt8(ascii: "=") || bytes[at] == UInt8(ascii: ">") || isSpace(bytes[at]) { at += 1 }
        return at < bytes.count ? at : nil
    }

    /// Where the value at `start` ends: at its closing quote, escaped as its
    /// opening one is; at the bracket that closes a list or an object; else
    /// at a space or what separates fields (or, `wholeLine`, nowhere before
    /// the line's end). One that isn't closed goes on to the line's end.
    private static func valueEnd(_ bytes: [UInt8], from start: Int, wholeLine: Bool) -> Int {
        var at = start, slashes = 0
        while at < bytes.count, bytes[at] == UInt8(ascii: "\\") {
            slashes += 1
            at += 1
        }
        if at < bytes.count, isQuote(bytes[at]) {
            let quote = bytes[at]
            var run = 0
            at += 1
            while at < bytes.count {
                if bytes[at] == quote, run <= slashes { return at + 1 }
                run = bytes[at] == UInt8(ascii: "\\") ? run + 1 : 0
                at += 1
            }
            return bytes.count
        }
        if wholeLine { return bytes.count }
        if start < bytes.count, bytes[start] == UInt8(ascii: "[") || bytes[start] == UInt8(ascii: "{") {
            var depth = 0
            for index in start..<bytes.count {
                if bytes[index] == UInt8(ascii: "[") || bytes[index] == UInt8(ascii: "{") { depth += 1 }
                if bytes[index] == UInt8(ascii: "]") || bytes[index] == UInt8(ascii: "}") { depth -= 1 }
                if depth == 0 { return index + 1 }
            }
            return bytes.count
        }
        var end = start
        while end < bytes.count, !isSpace(bytes[end]), !",;&\")]}".utf8.contains(bytes[end]) { end += 1 }
        return end
    }

    /// Whether a value beside `key`, `code` or `signature` goes: an unbroken
    /// run of 8 or more, or 4 digits or more.
    private static func looksKept(_ value: ArraySlice<UInt8>) -> Bool {
        value.split(whereSeparator: { isSpace($0) || isQuote($0) || $0 == UInt8(ascii: "\\") })
            .contains { $0.count >= 8 || $0.filter(isDigit).count >= 4 }
    }

    // MARK: 4. Addresses

    private static func markAddresses(_ bytes: [UInt8], _ marks: inout [Bool]) {
        var index = 0
        while index < bytes.count {
            guard !isSpace(bytes[index]), bytes[index] != UInt8(ascii: "\"") else {
                index += 1
                continue
            }
            let end = wordEnd(bytes, from: index), word = bytes[index..<end]
            defer { index = end }
            let scheme = find(Array("://".utf8), in: word)
            let host = scheme.map { $0 + 3 } ?? index
            // The user and password: up to the last @ of the host's part, or
            // any later one where a password may hold what ends that part.
            let part = word[host...].firstIndex { "/?#".utf8.contains($0) } ?? end
            if let at = word[host..<part].lastIndex(of: UInt8(ascii: "@")), scheme != nil || word[host..<at].contains(UInt8(ascii: ":")) {
                mark(host..<at, &marks)
            } else if let at = word[part...].lastIndex(of: UInt8(ascii: "@")), let colon = word[host..<part].firstIndex(of: UInt8(ascii: ":")),
                      !word[(colon + 1)..<part].allSatisfy(isDigit) || colon + 1 == part {
                mark(host..<at, &marks)
            }
            // The query and the fragment, a bare path's query too.
            let query = word[host...].firstIndex { $0 == UInt8(ascii: "?") || scheme != nil && $0 == UInt8(ascii: "#") }
            if let query, query + 1 < end, scheme != nil || word[..<query].contains(UInt8(ascii: "/")) { mark((query + 1)..<end, &marks) }
        }
    }

    // MARK: 5. What isn't sure

    /// How long a run has to be to be looked at.
    private static let longRun = 20

    /// Whether `text`, alone, would be taken out as unsure.
    static func isDoubtful(_ text: String) -> Bool { LogFilter(secrets: []).cleared(text.utf8).contains(taken) }

    private func markDoubtful(_ bytes: [UInt8], _ marks: inout [Bool]) {
        func isRun(_ index: Int) -> Bool {
            let byte = bytes[index]
            if Self.isAlphanumeric(byte) || "+/_-=".utf8.contains(byte) { return true }
            // `%2F`, and JSON's `\/`.
            if byte == UInt8(ascii: "%") { return index + 2 < bytes.count && Self.isHex(bytes[index + 1]) && Self.isHex(bytes[index + 2]) }
            return byte == UInt8(ascii: "\\") && index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "/")
        }
        var index = 0
        while index < bytes.count {
            guard isRun(index) else {
                index += 1
                continue
            }
            let start = index
            while index < bytes.count, isRun(index) { index += 1 }
            guard index - start >= Self.longRun else { continue }
            for piece in withoutIDs(bytes, start..<index) { Self.judge(bytes, piece, &marks) }
        }
    }

    /// What's left of a run beside the UUIDs and known ids in it.
    private func withoutIDs(_ bytes: [UInt8], _ run: Range<Int>) -> [Range<Int>] {
        var pieces: [Range<Int>] = [], from = run.lowerBound, index = run.lowerBound
        while index < run.upperBound {
            guard Self.isAlphanumeric(bytes[index]), index == run.lowerBound || !Self.isAlphanumeric(bytes[index - 1]) else {
                index += 1
                continue
            }
            var end = index
            if Self.isUUID(bytes, at: index, before: run.upperBound) {
                end = index + 36
            } else {
                var word = index
                while word < run.upperBound, Self.isAlphanumeric(bytes[word]) { word += 1 }
                if ids.contains(String(decoding: bytes[index..<word], as: UTF8.self)) { end = word }
            }
            guard end > index else {
                index += 1
                continue
            }
            if from < index { pieces.append(from..<index) }
            from = end
            index = end
        }
        if from < run.upperBound { pieces.append(from..<run.upperBound) }
        return pieces
    }

    private static func isUUID(_ bytes: [UInt8], at start: Int, before end: Int) -> Bool {
        guard start + 36 <= end, start + 36 == end || !isAlphanumeric(bytes[start + 36]) else { return false }
        return (0..<36).allSatisfy { [8, 13, 18, 23].contains($0) ? bytes[start + $0] == UInt8(ascii: "-") : isHex(bytes[start + $0]) }
    }

    private static func judge(_ bytes: [UInt8], _ piece: Range<Int>, _ marks: inout [Bool]) {
        // `name=value` is two, but for the = that ends base64.
        var end = piece.upperBound
        while end > piece.lowerBound, bytes[end - 1] == UInt8(ascii: "=") { end -= 1 }
        for side in split(bytes, piece.lowerBound..<end, at: UInt8(ascii: "=")) {
            let parts = split(bytes, side, at: UInt8(ascii: "/"))
            // A path, by its parts; base64 with a slash in it, whole.
            if parts.count == 1 || parts.allSatisfy({ $0.count >= longRun || isPlain(bytes[$0]) }) {
                for part in parts where part.count >= longRun && mixes(bytes, part) { mark(part, &marks) }
            } else if side.count >= longRun {
                mark(side, &marks)
            }
        }
    }

    private static func split(_ bytes: [UInt8], _ range: Range<Int>, at separator: UInt8) -> [Range<Int>] {
        bytes[range].split(separator: separator).map { $0.startIndex..<$0.endIndex }
    }

    /// Whether a short part of a path reads as a name: few changes between
    /// letters, capitals and digits for its length.
    private static func isPlain(_ part: ArraySlice<UInt8>) -> Bool {
        var changes = 0
        for index in part.indices.dropFirst() {
            let one = part[index - 1], next = part[index]
            if isLower(one) && (isUpper(next) || isDigit(next)) || isDigit(one) && (isLower(next) || isUpper(next)) || isUpper(one) && isDigit(next) { changes += 1 }
        }
        return changes <= 1 + part.count / 4
    }

    /// Whether a long run mixes kinds, and isn't a digest or a commit.
    private static func mixes(_ bytes: [UInt8], _ run: Range<Int>) -> Bool {
        let part = bytes[run]
        if part.contains(where: isDigit), part.contains(where: { isLower($0) || isUpper($0) }) {
            guard part.allSatisfy(isLowerHex) else { return true }
            if part.count == 64, run.lowerBound >= 7, lowered(bytes[(run.lowerBound - 7)..<run.lowerBound]) == "sha256:" { return false }
            return !(part.count == 40 && ["commit", "head", "sha", "revision"].contains(wordBefore(bytes, run.lowerBound)))
        }
        // Letters alone: words, or capitals strewn as only chance does.
        return part.split(whereSeparator: { !isAlphanumeric($0) }).contains { word in
            zip(word, word.dropFirst()).filter { isLower($0) && isUpper($1) }.count > word.count / 5
        }
    }

    /// The word right before `index`: `commit 1a2b…`, `head=1a2b…`.
    private static func wordBefore(_ bytes: [UInt8], _ index: Int) -> String {
        var end = index
        while end > 0, index - end < 4, !isAlphanumeric(bytes[end - 1]) { end -= 1 }
        var start = end
        while start > 0, isAlphanumeric(bytes[start - 1]) { start -= 1 }
        return lowered(bytes[start..<end])
    }
}

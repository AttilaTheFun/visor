// What `visor_logs` takes out of a log's lines (LogFilter), and what it reads
// of its files (LogReader): every secret Visor keeps, in every form, in every
// place of a line; what only looks like one; and lines that stay as they are.
// All values here are made up.

import Foundation
import Testing
@testable import VisorServer

@Suite struct LogFilterTests {
    private let session = "0abc1defghij2klmnop3qrst"
    private static let hex = String(repeating: "3fa94c07be15d826", count: 4)

    /// Kept secrets of each kind: a short password, a long one with spaces,
    /// quotes and a letter that isn't ASCII, a minted token, JSON, a PEM, a
    /// header's value, an id.
    private static let kept: [(value: String, secret: String)] = [
        ("Tr0ub4", "Tr0ub4"),
        ("hunter-two", "hunter-two"),
        ("correct \"horse\" b/ttery stäple", "correct \"horse\" b/ttery stäple"),
        (hex, hex),
        (#"{"current":"0011223344556677","keys":{"0011223344556677":{"key":"q83vEjRWeJCrze8SNFZ4kKvN7xI0VniQq83vEjRWeJA=","created":1}}}"#,
         "q83vEjRWeJCrze8SNFZ4kKvN7xI0VniQq83vEjRWeJA="),
        ("-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg\nabcdEFGH1234\n-----END PRIVATE KEY-----", "abcdEFGH1234"),
        ("Bearer opaque-value-of-a-server", "opaque-value-of-a-server"),
        ("8675309", "8675309"),
    ]

    private func clear(_ line: String, _ secrets: [String] = []) -> String { LogFilter(secrets: secrets, ids: [session]).cleared(line.utf8) }

    @Test func everyKeptSecretGoesInEveryForm() {
        let filter = LogFilter(secrets: Self.kept.map(\.value), ids: [session])
        for (_, secret) in Self.kept {
            let bytes = Array(secret.utf8)
            var forms = [secret, Data(bytes).base64EncodedString(), Data(bytes).base64EncodedString().replacingOccurrences(of: "=", with: ""),
                         Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_"),
                         secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!,
                         String(String(decoding: try! JSONEncoder().encode(secret), as: UTF8.self).dropFirst().dropLast()),
                         bytes.map { String(format: "%02x", $0) }.joined()]
            if bytes.count >= 12 { forms += [String(secret.prefix(12)), String(secret.suffix(12)), Data(("user:" + secret).utf8).base64EncodedString()] }
            for form in forms {
                for line in ["\(form)", "2026-12-31T08:12:21Z said \(form) to it", "(\(form))", "[\"\(form)\"]", "at /a/\(form)/b", "x \(form)."] {
                    let cleared = filter.cleared(line.utf8)
                    #expect(!cleared.contains(form) && cleared.contains(LogFilter.taken), "\(line) → \(cleared)")
                }
            }
        }
        // Nothing of a long one's middle is left beside what was found.
        #expect(filter.cleared("a \(Self.hex) b".utf8) == "a [taken out] b")
        // Kept ones go even where a commit or an id would stay.
        let commit = String(Self.hex.prefix(40))
        #expect(!filter.cleared("commit \(commit)".utf8).contains(commit))
        // A short one is a word of its own; in another word it says nothing.
        #expect(LogFilter(secrets: ["art"]).cleared("start the art now".utf8) == "start the [taken out] now")
        // A terminal's colours don't hide one.
        #expect(!filter.cleared("\u{1B}[31mhunter\u{1B}[0m-two".utf8).contains("two"))
    }

    @Test func credentialsGoByTheirShape() {
        for secret in ["ghp_16CharactersOfIt", "github_pat_11ABC_defg", "ghs_abc", "sk-ant-oat01-abc_def-g", "sk-or-v1-0011", "xoxb-12-34-ab", "AKIAIOSFODNN7EXAMPLE",
                       "AIzaSyExample", "ya29.a0Example", "glpat-abcdef", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2ln", "npm_abcdef", "visor://connect?code=abc"] {
            #expect(clear("sent \(secret) on") == "sent [taken out] on", "\(clear("sent \(secret) on"))")
        }
        #expect(clear("Authorization: Bearer abc def") == "Authorization: [taken out]")
        #expect(clear("with Bearer abc, then") == "with Bearer [taken out] then")
        #expect(clear("a token abc") == "a token [taken out]")
        #expect(clear("x -----BEGIN KEY----- a\\nb -----END KEY----- y") == "x [taken out]")
        #expect(clear("the disk-image and task-list") == "the disk-image and task-list")
    }

    @Test func valuesGoByTheNameBesideThem() {
        for (line, cleared) in [
            ("password=x next", "password=[taken out] next"), ("the app_password: x", "the app_password: [taken out]"),
            (#"{"accessToken":"a b\"c","n":1}"#, #"{"accessToken":[taken out],"n":1}"#),
            (#"{\"clientSecret\":\"a b\",\"n\":1}"#, #"{\"clientSecret\":[taken out],\"n\":1}"#),
            (#"{"tokens":["a","b"],"n":1}"#, #"{"tokens":[taken out],"n":1}"#),
            ("Cookie: a=b; c=d", "Cookie: [taken out]"), ("run --password abc now", "run --password [taken out] now"),
            ("api_key=abcdefgh", "api_key=[taken out]"), ("code: 1234", "code: [taken out]"), ("signature = 'abcd efghijkl'", "signature = [taken out]"),
            ("api key: 12-34", "api key: [taken out]"), ("credential: unclosed", "credential: [taken out]"), (#"secret: "never ends, a"#, "secret: [taken out]"),
        ] { #expect(clear(line) == cleared, "\(clear(line))") }
    }

    @Test func addressesLoseTheirUserAndQuery() {
        #expect(clear("to https://me:pw@host.example:8443/a/b?c=d&e=f#g and on") == "to https://[taken out]@host.example:8443/a/b?[taken out] and on")
        #expect(clear("to https://me:p/w@host.example/a") == "to https://[taken out]@host.example/a")
        #expect(clear("at \"https://host.example/a#frag\"") == "at \"https://host.example/a#[taken out]\"")
        #expect(clear("GET /api/x?y=z 200") == "GET /api/x?[taken out] 200")
        #expect(clear("me:pw@host") == "[taken out]@host")
    }

    @Test func whatIsntSureGoes() {
        for run in ["aB3dE5fG7hJ9kL1mN3pQ", "0123456789abcdef0123456789abcdef01234567", "qRsT/uVwX1/yZaB2/cDeF3gH", "a1b2%2Fc3d4%2Be5f6g7h8",
                    "QwErTyUiOpAsDfGhJkLz", "0123456789abcdef0123"] {
            #expect(clear("x \(run) y") == "x [taken out] y", "\(clear("x \(run) y"))")
        }
        #expect(clear(String(repeating: "a ", count: 5000)) == LogFilter.left, "too long")
        #expect(LogFilter(secrets: []).cleared([0x61, 0xFF, 0x62]) == LogFilter.left, "not text")
        #expect(clear("a\u{0}b") == LogFilter.left)
    }

    /// Real kinds of line, their values made up: as they were.
    @Test func harmlessLinesStayAsTheyAre() {
        for line in [
            "exit code: 1", "status code 403", "app key: the keychain can't be read", "error code: 1234", "exitCode=12345",
            "2026-12-31T08:12:21Z session \(session) (“Fix the build”): its agent started in the Sessions container",
            "2026-12-31T08:12:21Z container: booted in 1.2 s, 4 CPUs, 64 GB memory",
            "folder /Volumes/Sessions/Claude/17afb405-f4b9-40c6-969f-1581b634a016/checkout/libraries/visor_server/Sources",
            "agent 17AFB405-F4B9-40C6-969F-1581B634A016 ended",
            "image registry.example/team/image@sha256:\(Self.hex) unpacked",
            "at commit 0123456789abcdef0123456789abcdef01234567, head=0123456789abcdef0123456789abcdef01234567",
            #"{"time":"2026-12-31T08:12:21Z","host":"api.host.example","port":443,"lease":"visor-sessions","route":"egress","outcome":"tunnelled"}"#,
            "the containerizationMachinesController and visor-sessions-container-relay answered",
            "GET /api/sessions 200 in 12 ms", "https://host.example:7443/api/state answered 502", "a\ttab",
        ] { #expect(clear(line, [Self.hex + "x"].map { String($0.reversed()) }) == line, "\(clear(line))") }
    }

    // MARK: Reading

    private func log(_ text: String, _ before: String? = nil) throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("visor-logs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try [("a.log.1", before), ("a.log", text)].compactMap { name, text in
            guard let text else { return nil }
            let file = folder.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            return file
        }
    }

    private func read(_ files: [URL], _ ask: LogReader.Ask = .init(), secrets: [String] = []) throws -> LogReader.Found {
        defer { try? FileManager.default.removeItem(at: files[0].deletingLastPathComponent()) }
        return try LogReader(filter: LogFilter(secrets: secrets)).read(files, ask)
    }

    @Test func readsTheNewestLinesBetweenTwoTimes() throws {
        let old = "2026-12-31T08:00:00Z one\n2026-12-31T08:01:00Z two\n", new = "2026-12-31T08:02:00Z three\n  more of three\n2026-12-31T08:03:00Z four\n"
        var found = try read(try log(new, old))
        #expect(found.lines.count == 5 && found.lines.first?.hasSuffix("one") == true && !found.more)
        #expect(found.first == "2026-12-31T08:00:00" && found.last == "2026-12-31T08:03:00")
        found = try read(try log(new, old), .init(lines: 2))
        #expect(found.lines == ["  more of three", "2026-12-31T08:03:00Z four"] && found.more && found.back == "2026-12-31T08:02:00")
        found = try read(try log(new, old), .init(since: "2026-12-31T08:01:00", until: "2026-12-31T08:02:00"))
        #expect(found.lines == ["2026-12-31T08:01:00Z two", "2026-12-31T08:02:00Z three", "  more of three"] && !found.more)
        found = try read(try log("no\ntimes\n"), .init(since: "2026-12-31T08:01:00"))
        #expect(found.lines == ["no", "times"] && found.untimed)
    }

    /// Asked for a part of a secret, the log doesn't say whether it's there.
    @Test func searchesOnlyWhatIsLeft() throws {
        let text = "2026-12-31T08:00:00Z password hunter-two given\n2026-12-31T08:01:00Z Fine\n"
        for word in ["hunter-two", "hunter", "two"] { #expect(try read(try log(text), .init(search: word), secrets: ["hunter-two"]).lines.isEmpty) }
        #expect(try read(try log(text), .init(search: "fine"), secrets: ["hunter-two"]).lines == ["2026-12-31T08:01:00Z Fine"])
    }

    @Test func aPEMBlockIsLeftOutWhole() throws {
        let held = LogFilter.left, block = "-----BEGIN KEY-----\nab\ncd\n-----END KEY-----\n"
        #expect(try read(try log("a\n" + block + "b\n")).lines == ["a", held, held, held, held, "b"])
        // One with no end ends at the next line with a time; one with no
        // beginning goes back to the last.
        #expect(try read(try log("-----BEGIN KEY-----\nab\n2026-12-31T08:00:00Z b\n")).lines == [held, held, "2026-12-31T08:00:00Z b"])
        #expect(try read(try log("2026-12-31T08:00:00Z b\nab\n-----END KEY-----\n")).lines == ["2026-12-31T08:00:00Z b", held, held])
    }

    /// Another line in the middle of a key: nothing of the key comes out,
    /// before it or after, with an end or without.
    @Test func aLineInsideAPEMBlockLetsNothingOut() throws {
        let key = ["MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgabcdefghijklmnopq", "AbCdEfGh", "QQ=="], held = LogFilter.left
        let timed = "2026-12-31T08:00:00Z a session began"
        for end in [["-----END PRIVATE KEY-----"], []] {
            for at in 0...key.count {
                var lines = ["-----BEGIN PRIVATE KEY-----"] + key
                lines.insert(timed, at: at + 1)
                let found = try read(try log((lines + end + ["then this happened", "done"]).joined(separator: "\n"))).lines
                #expect(found.filter { $0 != held }.starts(with: [timed]) && found.last == "done", "\(found)")
                for part in key { #expect(!found.joined(separator: "\n").contains(part)) }
            }
        }
    }

    /// A log past what one call looks through: how far back it got, and the
    /// rest with `until`.
    @Test func aLongLogIsReadInParts() throws {
        let line = String(repeating: "word ", count: 200), start = Date(timeIntervalSince1970: 1_798_700_000)
        let text = (0..<4000).map { "\(LogTime.text(start.addingTimeInterval(Double($0))))Z \($0 == 5 ? "needle" : line)\n" }.joined()
        let files = try log(text)
        defer { try? FileManager.default.removeItem(at: files[0].deletingLastPathComponent()) }
        let reader = LogReader(filter: LogFilter(secrets: []))
        var found = try reader.read(files, .init(lines: 1000))
        #expect(found.more && found.lines.count < 300 && found.lines.joined().utf8.count <= LogReader.mostBytes)
        #expect(found.last == LogTime.text(start.addingTimeInterval(3999)))
        found = try reader.read(files, .init(until: LogTime.text(start.addingTimeInterval(20)), lines: 30))
        #expect(found.lines.count == 21 && found.lines[5].hasSuffix("needle") && !found.more)
        found = try reader.read(files, .init(search: "needle"))
        #expect(found.lines.count == 1 && !found.more)
    }
}

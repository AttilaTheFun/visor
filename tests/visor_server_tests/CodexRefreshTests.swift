// The Sessions container's Codex sign-in refreshed ahead (CodexRefresh, run
// in the guest as `visor-agent-host codex-refresh`): when it's due, the
// request it sends (Codex's own), what it writes back and what it keeps,
// that it holds Codex's auth.lock from reading the file to writing it, and
// that what it says never carries a token. The token endpoint is played by
// the `post` it's given; every token is a stand-in.

import Foundation
import Synchronization
@testable import VisorMCPBridge
import VisorProtocol
import Testing

struct CodexRefreshTests {
    /// A stand-in JWT expiring at `exp`.
    static func jwt(exp: Double) -> String {
        func part(_ object: JSONValue) -> String {
            Data(object.encoded().utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        return part(.object(["alg": .string("none")])) + "." + part(.object(["exp": .number(exp)])) + ".sig"
    }

    static let now = Date(timeIntervalSince1970: 2_000_000_000)

    /// auth.json with its access token expiring `in` seconds from `now`,
    /// last refreshed `refreshed` seconds before it.
    static func auth(expiresIn: Double, refreshed: Double = 3600, refreshToken: String = "rt-stand-in-1",
                     provenance: JSONValue? = nil) -> JSONValue {
        var tokens: [String: JSONValue] = ["id_token": .string(jwt(exp: now.timeIntervalSince1970 + expiresIn)),
                                           "access_token": .string(jwt(exp: now.timeIntervalSince1970 + expiresIn)),
                                           "refresh_token": .string(refreshToken), "account_id": .string("acct-stand-in")]
        if let provenance { tokens["oauth_provenance"] = provenance }
        let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-refreshed))
        return .object(["OPENAI_API_KEY": .null, "tokens": .object(tokens), "last_refresh": .string(stamp),
                        "something_else": .string("kept")])
    }

    @Test func whenItsDue() {
        #expect(CodexRefresh.standing(nil, now: Self.now) == CodexRefresh.Outcome(.signedOut))
        #expect(CodexRefresh.standing(.object(["OPENAI_API_KEY": .string("sk-stand-in")]), now: Self.now)?.kind == .signedOut,
                "an API key alone: nothing to refresh")
        let fresh = CodexRefresh.standing(Self.auth(expiresIn: 3 * 3600), now: Self.now)
        #expect(fresh?.kind == .fresh && fresh?.expires == Self.now.timeIntervalSince1970 + 3 * 3600)
        #expect(CodexRefresh.standing(Self.auth(expiresIn: 20 * 60), now: Self.now) == nil, "within half an hour of expiry: due")
        #expect(CodexRefresh.standing(Self.auth(expiresIn: -60), now: Self.now) == nil, "expired: due")
        #expect(CodexRefresh.standing(Self.auth(expiresIn: 3 * 3600, refreshed: 8 * 24 * 3600), now: Self.now) == nil,
                "last refreshed over a week ago: due")
    }

    /// Codex's own request: its endpoint and client id, unless the issuer it
    /// signed in with or the overrides say otherwise.
    @Test func theRequestIsCodexs() throws {
        let request = CodexRefresh.request(Self.auth(expiresIn: 60), environment: [:])
        #expect(request.url == "https://auth.openai.com/oauth/token")
        let body = try #require(parseJSON(String(decoding: request.body, as: UTF8.self)))
        #expect(body == .object(["client_id": .string("app_EMoamEEZ73f0CkXaXp7hrann"), "grant_type": .string("refresh_token"),
                                 "refresh_token": .string("rt-stand-in-1")]))
        let issued = CodexRefresh.request(Self.auth(expiresIn: 60, provenance: .object(["issuer": .string("https://issuer.example/"),
                                                                                        "client_id": .string("app_other")])),
                                          environment: [:])
        #expect(issued.url == "https://issuer.example/oauth/token")
        #expect(parseJSON(String(decoding: issued.body, as: UTF8.self))?["client_id"].string == "app_other")
        let overridden = CodexRefresh.request(Self.auth(expiresIn: 60), environment: [CodexRefresh.endpointVariable: "http://127.0.0.1:9/t"])
        #expect(overridden.url == "http://127.0.0.1:9/t")
    }

    /// A refusal's OAuth code alone: never the rest of the body.
    @Test func aRefusalSaysItsCodeOnly() {
        #expect(CodexRefresh.errorCode(Data(#"{"error":"refresh_token_reused","error_description":"rt-stand-in-1 was used"}"#.utf8))
                == "refresh_token_reused")
        #expect(CodexRefresh.errorCode(Data(#"{"error":{"code":"invalid_grant","message":"x"}}"#.utf8)) == "invalid_grant")
        #expect(CodexRefresh.errorCode(Data(#"{"error":"has spaces and rt-stand-in-1"}"#.utf8)) == nil)
        #expect(CodexRefresh.errorCode(Data("not json rt-stand-in-1".utf8)) == nil)
    }

    private func folder() throws -> String {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-refresh-\(UUID().uuidString.prefix(8))").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        return home
    }

    private func write(_ auth: JSONValue, in home: String) {
        FileManager.default.createFile(atPath: home + "/auth.json", contents: Data(auth.encoded().utf8), attributes: [.posixPermissions: 0o600])
    }

    /// Due: refreshed once, the new tokens and `last_refresh` written (0600),
    /// the rest kept; what it says has no token in it.
    @Test func dueItsRefreshedAndWrittenBack() throws {
        let home = try folder()
        defer { try? FileManager.default.removeItem(atPath: home) }
        write(Self.auth(expiresIn: 60), in: home)
        let asked = Mutex<[CodexRefresh.Request]>([])
        let newAccess = Self.jwt(exp: Self.now.timeIntervalSince1970 + 3600)
        let outcome = CodexRefresh.run(home: home, environment: [:], now: { Self.now }) { request in
            asked.withLock { $0.append(request) }
            let answer = JSONValue.object(["access_token": .string(newAccess), "refresh_token": .string("rt-stand-in-2")])
            return (200, Data(answer.encoded().utf8))
        }
        #expect(outcome.kind == .refreshed && outcome.expires == Self.now.timeIntervalSince1970 + 3600 && outcome.status == 200)
        #expect(asked.withLock { $0.count } == 1)
        let written = try #require(FileManager.default.contents(atPath: home + "/auth.json").flatMap { parseJSON(String(decoding: $0, as: UTF8.self)) })
        #expect(written["tokens"]["access_token"].string == newAccess)
        #expect(written["tokens"]["refresh_token"].string == "rt-stand-in-2")
        #expect(written["tokens"]["id_token"] == Self.auth(expiresIn: 60)["tokens"]["id_token"], "not given: kept")
        #expect(written["tokens"]["account_id"].string == "acct-stand-in" && written["something_else"].string == "kept")
        #expect(CodexRefresh.date(written["last_refresh"].string) == Self.now)
        let mode = try FileManager.default.attributesOfItem(atPath: home + "/auth.json")[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(!FileManager.default.fileExists(atPath: home + "/auth.json.visor-refresh"))
        let said = outcome.json.encoded()
        #expect(!said.contains("rt-stand-in") && !said.contains(newAccess))
        // Fresh now: the next run sends nothing.
        let again = CodexRefresh.run(home: home, environment: [:], now: { Self.now }) { _ in
            Issue.record("nothing to refresh")
            return nil
        }
        #expect(again.kind == .fresh)
    }

    /// Refused: said with its status and code, the file left as it was, and
    /// no token in what it says.
    @Test func aRefusalLeavesTheFile() throws {
        let home = try folder()
        defer { try? FileManager.default.removeItem(atPath: home) }
        write(Self.auth(expiresIn: 60), in: home)
        let before = FileManager.default.contents(atPath: home + "/auth.json")
        let outcome = CodexRefresh.run(home: home, environment: [:], now: { Self.now }) { _ in
            (400, Data(#"{"error":"refresh_token_reused","error_description":"rt-stand-in-1"}"#.utf8))
        }
        #expect(outcome == CodexRefresh.Outcome(.failed, status: 400, error: "refresh_token_reused"))
        #expect(FileManager.default.contents(atPath: home + "/auth.json") == before)
        #expect(!outcome.json.encoded().contains("rt-stand-in"))
        #expect(CodexRefresh.Outcome(json: outcome.json) == outcome)
    }

    /// Under Codex's lock: while another holds `auth.lock`, nothing is read
    /// or sent, and it says so once it's waited.
    @Test func itWaitsForCodexsLock() throws {
        let home = try folder()
        defer { try? FileManager.default.removeItem(atPath: home) }
        write(Self.auth(expiresIn: 60), in: home)
        let held = open(home + "/auth.lock", O_CREAT | O_RDWR, 0o600)
        #expect(held >= 0 && flock(held, LOCK_EX) == 0)
        let outcome = CodexRefresh.run(home: home, environment: [:], now: { Self.now }, wait: 1) { _ in
            Issue.record("sent while Codex held its lock")
            return nil
        }
        #expect(outcome.kind == .failed && outcome.message?.contains("lock") == true)
        flock(held, LOCK_UN)
        close(held)
        let after = CodexRefresh.run(home: home, environment: [:], now: { Self.now }, wait: 1) { _ in
            (200, Data(JSONValue.object(["access_token": .string(Self.jwt(exp: Self.now.timeIntervalSince1970 + 3600))]).encoded().utf8))
        }
        #expect(after.kind == .refreshed, "let go: it goes ahead")
    }
}

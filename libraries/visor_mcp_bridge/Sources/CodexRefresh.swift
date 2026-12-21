// `visor-agent-host codex-refresh`: the Sessions container's Codex sign-in
// refreshed ahead of its expiry, once, under Codex's own lock
// (docs/containers.md, "Codex's sign-in"). Every Codex session in the
// container shares one sign-in (`$CODEX_HOME/auth.json`, on Sessions).
// Codex refreshes it itself when its access token is within minutes of
// expiry, but its refresh request goes out before it takes its file lock,
// so two sessions at that moment can both spend the same refresh token, and
// the loser is signed out ("refresh_token_reused"). So Visor refreshes
// first: the server runs this in the container every few minutes, and it
// refreshes only when the access token expires within `ahead` (or the last
// refresh is older than `stale`), holding `$CODEX_HOME/auth.lock` (flock,
// as Codex takes it) from reading the file to writing it back. Codex's
// sessions then find fresh tokens and never refresh themselves.
//
// The request is Codex's own (its login crate's refresh): a JSON POST to
// `<issuer>/oauth/token` with its client id, `grant_type=refresh_token` and
// the refresh token. Only the three tokens and `last_refresh` change in the
// file; the rest of it is kept as it was. It's written to a file beside it
// (0600) and renamed over it, as Codex writes it.
//
// It prints one JSON line, what the server keeps and Settings shows:
// `{"outcome": "fresh" | "refreshed" | "signedOut" | "failed", "expires":
// <seconds since 1970>, "status": <HTTP status>, "error": <OAuth error
// code>, "message": …}`. Never a token: an error is its OAuth code alone
// (a short word), never the answer's body.

import CVisorPOSIX
import Foundation
import VisorProtocol

public enum CodexRefresh {
    /// Codex's token endpoint and client id (its login crate's
    /// REFRESH_TOKEN_URL and CLIENT_ID), and the variables that override
    /// them, as they do Codex's.
    public static let endpoint = "https://auth.openai.com/oauth/token"
    public static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    public static let endpointVariable = "CODEX_REFRESH_TOKEN_URL_OVERRIDE"
    public static let clientIDVariable = "CODEX_OAUTH_CLIENT_ID_OVERRIDE"
    /// Refreshed when its access token expires within this (Codex's own
    /// refresh starts 5 minutes before).
    public static let ahead: TimeInterval = 30 * 60
    /// Refreshed when the last refresh is older than this (Codex's: 8 days).
    public static let stale: TimeInterval = 7 * 24 * 3600

    /// What a run came to.
    public struct Outcome: Equatable, Sendable {
        public enum Kind: String, Sendable { case fresh, refreshed, signedOut, failed }
        public var kind: Kind
        /// When the access token expires, in seconds since 1970.
        public var expires: Double?
        public var status: Int?
        public var error: String?
        public var message: String?

        public init(_ kind: Kind, expires: Double? = nil, status: Int? = nil, error: String? = nil, message: String? = nil) {
            self.kind = kind
            self.expires = expires
            self.status = status
            self.error = error
            self.message = message
        }

        public var json: JSONValue {
            var o: [String: JSONValue] = ["outcome": .string(kind.rawValue)]
            if let expires { o["expires"] = .number(expires) }
            if let status { o["status"] = .number(Double(status)) }
            if let error { o["error"] = .string(error) }
            if let message { o["message"] = .string(message) }
            return .object(o)
        }

        public init?(json: JSONValue) {
            guard let kind = json["outcome"].string.flatMap(Kind.init(rawValue:)) else { return nil }
            self.init(kind, expires: json["expires"].double, status: json["status"].int, error: json["error"].string,
                      message: json["message"].string)
        }
    }

    /// The request: where it goes and its body.
    public struct Request: Equatable, Sendable {
        public var url: String
        public var body: Data
    }

    /// When `jwt` expires (its `exp`), if it says.
    public static func expiry(of jwt: String) -> Double? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload) else { return nil }
        return parseJSON(String(decoding: data, as: UTF8.self))?["exp"].double
    }

    /// `last_refresh` as Codex writes it (RFC 3339, fractions or not).
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let withFractions = ISO8601DateFormatter()
        withFractions.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFractions.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// What `auth` (auth.json) calls for at `now`: nil to refresh it; else
    /// the outcome without one (signed out, or fresh until it expires).
    public static func standing(_ auth: JSONValue?, now: Date) -> Outcome? {
        guard let tokens = auth?["tokens"], let refresh = tokens["refresh_token"].string, !refresh.isEmpty else {
            return Outcome(.signedOut)
        }
        let expires = tokens["access_token"].string.flatMap(expiry(of:))
        let soon = expires.map { $0 - now.timeIntervalSince1970 < ahead } ?? true
        let old = date(auth?["last_refresh"].string).map { now.timeIntervalSince($0) > stale } ?? true
        return soon || old ? nil : Outcome(.fresh, expires: expires)
    }

    /// The refresh request for `auth`'s tokens, with `environment`'s
    /// overrides; the endpoint the issuer it was signed in with names, if
    /// it says, as Codex does.
    public static func request(_ auth: JSONValue, environment: [String: String]) -> Request {
        let tokens = auth["tokens"]
        let provenance = tokens["oauth_provenance"]
        let issuer = provenance["issuer"].string?.trimmingCharacters(in: .whitespaces)
        let url = environment[endpointVariable]
            ?? issuer.flatMap { $0.isEmpty ? nil : String($0.trimmingSuffix("/")) + "/oauth/token" } ?? endpoint
        let client = provenance["client_id"].string.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            ?? environment[clientIDVariable].flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? clientID
        let body = JSONValue.object(["client_id": .string(client), "grant_type": .string("refresh_token"),
                                     "refresh_token": .string(tokens["refresh_token"].string ?? "")])
        return Request(url: url, body: Data(body.encoded().utf8))
    }

    /// `auth` with the answer's tokens (those it gave) and `last_refresh`
    /// now; nil when the answer has no access token.
    public static func applied(_ answer: JSONValue, to auth: JSONValue, now: Date) -> JSONValue? {
        guard case .object(var file) = auth, case .object(var tokens) = auth["tokens"],
              let access = answer["access_token"].string, !access.isEmpty else { return nil }
        tokens["access_token"] = .string(access)
        for name in ["id_token", "refresh_token"] {
            if let value = answer[name].string, !value.isEmpty { tokens[name] = .string(value) }
        }
        file["tokens"] = .object(tokens)
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        file["last_refresh"] = .string(stamp.string(from: now))
        return .object(file)
    }

    /// The OAuth error code in a refusal's body (`error`, or `error.code`),
    /// when it's a short word: never more of the body, which may echo the
    /// token.
    public static func errorCode(_ body: Data) -> String? {
        guard let answer = parseJSON(String(decoding: body, as: UTF8.self)) else { return nil }
        let code = answer["error"].string ?? answer["error"]["code"].string
        guard let code, code.count <= 64, code.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-" }) else {
            return nil
        }
        return code
    }

    /// Posts a request: the answer's status and body, or nil when there is
    /// none (unreachable).
    public typealias Post = @Sendable (Request) -> (status: Int, body: Data)?

    /// One run in `home` (CODEX_HOME): its lock taken (waiting up to
    /// `wait` seconds), the file read, refreshed if it's due, and written.
    public static func run(home: String, environment: [String: String], now: @Sendable () -> Date = Date.init,
                           wait: Int = 60, post: Post) -> Outcome {
        let lock = home + "/auth.lock"
        let descriptor = open(lock, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return Outcome(.failed, message: "\(lock) can't be opened (errno \(errno))") }
        defer { close(descriptor) }
        var waited = 0
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard waited < wait * 10 else { return Outcome(.failed, message: "Codex's lock was held for \(wait) seconds") }
            usleep(100_000)
            waited += 1
        }
        defer { flock(descriptor, LOCK_UN) }
        let file = home + "/auth.json"
        let auth = FileManager.default.contents(atPath: file).flatMap { parseJSON(String(decoding: $0, as: UTF8.self)) }
        if let standing = standing(auth, now: now()) { return standing }
        guard let auth else { return Outcome(.signedOut) }
        let request = request(auth, environment: environment)
        guard let answer = post(request) else { return Outcome(.failed, message: "the token endpoint couldn't be reached") }
        guard (200..<300).contains(answer.status) else {
            return Outcome(.failed, status: answer.status, error: errorCode(answer.body))
        }
        guard let given = parseJSON(String(decoding: answer.body, as: UTF8.self)), let updated = applied(given, to: auth, now: now()) else {
            return Outcome(.failed, status: answer.status, message: "the token endpoint's answer had no access token")
        }
        let written = home + "/auth.json.visor-refresh"
        guard FileManager.default.createFile(atPath: written, contents: Data(updated.encoded().utf8), attributes: [.posixPermissions: 0o600]),
              rename(written, file) == 0 else {
            unlink(written)
            return Outcome(.failed, status: answer.status, message: "auth.json couldn't be written (errno \(errno))")
        }
        return Outcome(.refreshed, expires: updated["tokens"]["access_token"].string.flatMap(expiry(of:)), status: answer.status)
    }
}

private extension String {
    func trimmingSuffix(_ suffix: Character) -> Substring {
        var end = endIndex
        while end > startIndex, self[index(before: end)] == suffix { end = index(before: end) }
        return self[..<end]
    }
}

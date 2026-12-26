// A GitHub personal access token of the owner's, for the admin container
// alone (docs/containers.md, "A personal token"): pasted on this Mac, kept
// in the data-protection keychain (PersonalGitHubTokenStore), sent by
// agent-proxy to GitHub's own hosts on the admin container's streams. Taken
// only once GitHub has said whose it is and what it may do: a classic one
// (an outside collaborator's access needs that), of the owner's own
// account, with the scopes the admin container needs, and with an end.
// Its text is never logged or said: `description` is the account alone.

import Foundation

public struct PersonalGitHubToken: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// What the trail and Settings call it.
    public static let name = "personal token"
    /// What the admin container needs of it.
    static let scopes = ["repo", "workflow"]
    /// The days before its end at which the owner is told, and at its end.
    static let warnings = [14, 3, 0]

    let token: String
    /// The account it is of, as GitHub said.
    public let login: String
    public let account: Int
    /// When it ends (seconds since 1970).
    public let until: Double
    /// The warnings said, by their days.
    var warned: [Int] = []

    public var description: String { "@\(login)'s personal token" }
    public var debugDescription: String { description }

    /// Why a pasted token isn't taken, in words for the owner.
    public struct Refusal: Error, Equatable, CustomStringConvertible {
        public let description: String
        /// GitHub didn't say when it ends: the owner is asked.
        public let asksEnd: Bool

        public init(description: String, asksEnd: Bool = false) {
            self.description = description
            self.asksEnd = asksEnd
        }
    }

    /// What was pasted, as a classic token's text; before GitHub is asked.
    public static func classic(_ pasted: String) throws(Refusal) -> String {
        let token = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw Refusal(description: "Paste a token first.") }
        guard !token.hasPrefix("github_pat_") else {
            throw Refusal(description: "That is a fine-grained token. Use a classic one: GitHub gives a fine-grained token no access to "
                          + "repositories where you are an outside collaborator.")
        }
        guard token.hasPrefix("ghp_"), token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
            throw Refusal(description: "That isn't a classic personal access token (one begins with ghp_).")
        }
        return token
    }

    /// `token` as GitHub answered its `/user`: the token to keep, or why
    /// not. `owner` is the account signed in to GitHub in the owner's apps;
    /// `typed` the end the owner gave, used only where GitHub names none.
    public static func checked(_ token: String, status: Int, header: (String) -> String?, body: Data, owner: Int, typed: Date? = nil,
                               now: Date = Date()) throws(Refusal) -> PersonalGitHubToken {
        guard status != 401 else { throw Refusal(description: "GitHub turned the token down: it is wrong, revoked or expired.") }
        guard status == 200, let user = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let login = user["login"] as? String, !login.isEmpty, let account = (user["id"] as? NSNumber)?.intValue else {
            throw Refusal(description: "GitHub couldn't be asked about the token (status \(status)). Try again.")
        }
        guard account == owner else {
            throw Refusal(description: "The token is @\(login)'s, not the account you are signed in with in Shireworks.")
        }
        let granted = (header("X-OAuth-Scopes") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let missing = scopes.filter { !granted.contains($0) }
        guard missing.isEmpty else {
            throw Refusal(description: "The token lacks the \(missing.joined(separator: " and ")) scope\(missing.count == 1 ? "" : "s").")
        }
        let end: Date
        if let said = header("GitHub-Authentication-Token-Expiration") {
            guard let read = date(said) else {
                throw Refusal(description: "GitHub's date for the token's end couldn't be read. Nothing was kept.")
            }
            end = read
        } else if let typed {
            end = typed
        } else {
            throw Refusal(description: "GitHub names no end for this token. If it has one, enter it and save again; if it has none, "
                          + "make a token that expires.", asksEnd: true)
        }
        guard end > now else { throw Refusal(description: "That end has passed.") }
        return PersonalGitHubToken(token: token, login: login, account: account, until: end.timeIntervalSince1970)
    }

    /// GitHub's date: "2027-03-01 09:30:00 UTC", or with an offset ("-0800").
    static func date(_ said: String) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        let text = said.trimmingCharacters(in: .whitespaces)
        for pattern in ["yyyy-MM-dd HH:mm:ss 'UTC'", "yyyy-MM-dd HH:mm:ss Z"] {
            format.dateFormat = pattern
            if let date = format.date(from: text) { return date }
        }
        return nil
    }

    public func hasEnded(_ now: Date = Date()) -> Bool { now.timeIntervalSince1970 >= until }

    /// The warning due now and not yet said, by its days: the latest alone,
    /// so a Mac that was off says one, not three.
    func warningDue(_ now: Date) -> Int? {
        let left = until - now.timeIntervalSince1970
        guard let due = Self.warnings.filter({ left <= Double($0) * 86400 }).min() else { return nil }
        return warned.contains(due) ? nil : due
    }

    /// The day it ends, for people: "2027-03-01".
    public var endDay: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: Date(timeIntervalSince1970: until))
    }
}

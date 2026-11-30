// The Claude accounts the Anthropic interceptor chooses from (docs/
// containers.md, "Claude's credential"): each request goes on with the
// preferred one (the active one, first in the order given) unless it is
// marked: at its limit until its reset time (ClaudeLimit), or failing (Anthropic
// refused it as a credential) for a while; then with the next not marked,
// when failover is on; with all marked, with the preferred, for Anthropic to
// say why. A mark holds for the token it was made for alone: a name given a
// new token starts clear. Once a mark has passed, the preferred is used
// again. Each switch is logged by name, never a token, and every change is
// told (`changed`) for the server to show.

import Foundation

/// The accounts, chosen from for each request.
public final class ClaudeCredentialPool: Sendable {
    /// One account: its name and token.
    public struct Credential: Sendable, Equatable {
        public var name: String
        public var token: String

        public init(name: String, token: String) {
            self.name = name
            self.token = token
        }
    }

    /// What there is to choose from now: the accounts, the preferred first,
    /// and whether to go on with the next at a limit.
    public struct Given: Sendable {
        public var credentials: [Credential]
        public var failover: Bool

        public init(credentials: [Credential], failover: Bool) {
            self.credentials = credentials
            self.failover = failover
        }
    }

    /// Why one is passed over.
    public enum Reason: String, Sendable {
        case limited, failing
    }

    /// One passed over, until `until`, for the token it was made for.
    struct Mark: Sendable {
        var reason: Reason
        var until: Date
        var fingerprint: Int
    }

    /// How they stand: the one used last, and each marked (its reason and
    /// until when): names alone.
    public struct Snapshot: Sendable, Equatable {
        public var using: String?
        public var marks: [String: Marked]

        public struct Marked: Sendable, Equatable {
            public var reason: Reason
            public var until: Date
        }
    }

    /// How long one Anthropic refused as a credential is passed over.
    static let failingFor: TimeInterval = 10 * 60

    private let given: @Sendable () -> Given
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void
    private let changed: @Sendable (Snapshot) -> Void
    private let state = Locked<(using: String?, marks: [String: Mark])>((nil, [:]))

    public init(given: @escaping @Sendable () -> Given, now: @escaping @Sendable () -> Date = { Date() },
                log: @escaping @Sendable (String) -> Void, changed: @escaping @Sendable (Snapshot) -> Void = { _ in }) {
        self.given = given
        self.now = now
        self.log = log
        self.changed = changed
    }

    /// One token alone, as the interceptor took before there were names.
    public convenience init(token: @escaping @Sendable () -> String?, log: @escaping @Sendable (String) -> Void) {
        self.init(given: {
            let kept = token()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Given(credentials: kept.isEmpty ? [] : [Credential(name: "default", token: kept)], failover: false)
        }, log: log)
    }

    /// The accounts with a token, trimmed, in their order.
    private func current() -> Given {
        var given = given()
        given.credentials = given.credentials.compactMap { credential in
            let token = credential.token.trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty ? nil : Credential(name: credential.name, token: token)
        }
        return given
    }

    /// The time by its clock.
    var currentTime: Date { now() }

    /// Whether there's any to send with.
    var hasAny: Bool { !current().credentials.isEmpty }

    /// The one a request goes on with now; nil with none kept.
    func choose() -> Credential? {
        let given = current()
        guard let preferred = given.credentials.first else { return nil }
        return settle(given) { marks in
            guard given.failover else { return preferred }
            return given.credentials.first { marks[$0.name] == nil } ?? preferred
        }
    }

    /// The one to send a request again with, refused at `refused`'s limit:
    /// the next not marked; nil when failover is off or there is none.
    func next(after refused: Credential) -> Credential? {
        let given = current()
        guard given.failover else { return nil }
        var found: Credential?
        _ = settle(given) { marks in
            found = given.credentials.first { $0.name != refused.name && marks[$0.name] == nil }
            return found
        }
        return found
    }

    /// `credential` marked at its limit until `until`.
    func limited(_ credential: Credential, until: Date) {
        mark(credential, Mark(reason: .limited, until: until, fingerprint: credential.token.hashValue))
        log("claude: \(credential.name) is at its limit until \(Self.time(until))")
    }

    /// `credential` refused by Anthropic as a credential: passed over for a while.
    func failing(_ credential: Credential) {
        mark(credential, Mark(reason: .failing, until: now().addingTimeInterval(Self.failingFor), fingerprint: credential.token.hashValue))
        log("claude: \(credential.name) was refused as a credential (401)")
    }

    /// `credential` answered: a failing mark taken off.
    func answered(_ credential: Credential) {
        let snapshot: Snapshot? = state.withLock { state in
            guard state.marks[credential.name]?.reason == .failing else { return nil }
            state.marks[credential.name] = nil
            return Self.snapshot(state)
        }
        if let snapshot { changed(snapshot) }
    }

    /// How they stand now.
    public var snapshot: Snapshot { state.withLock { Self.snapshot($0) } }

    private func mark(_ credential: Credential, _ mark: Mark) {
        let snapshot = state.withLock { state in
            state.marks[credential.name] = mark
            return Self.snapshot(state)
        }
        changed(snapshot)
    }

    /// The marks that passed (or were for another token, or an account no
    /// longer kept) taken off, then the one `pick` picks made the one in
    /// use, the switch logged.
    private func settle(_ given: Given, pick: ([String: Mark]) -> Credential?) -> Credential? {
        let at = now()
        var line: String?
        let (picked, snapshot): (Credential?, Snapshot?) = state.withLock { state in
            var touched = false
            for (name, mark) in state.marks {
                let token = given.credentials.first { $0.name == name }?.token
                if mark.until <= at || token?.hashValue != mark.fingerprint {
                    state.marks[name] = nil
                    touched = true
                }
            }
            let picked = pick(state.marks)
            if let picked, picked.name != state.using {
                line = Self.switchLine(from: state.using, to: picked.name, preferred: given.credentials.first?.name, marks: state.marks)
                state.using = picked.name
                touched = true
            }
            return (picked, touched ? Self.snapshot(state) : nil)
        }
        if let line { log(line) }
        if let snapshot { changed(snapshot) }
        return picked
    }

    private static func switchLine(from old: String?, to new: String, preferred: String?, marks: [String: Mark]) -> String {
        guard let old else { return "claude: using \(new)" }
        if let mark = marks[old] {
            return mark.reason == .limited
                ? "claude: switched from \(old) to \(new): \(old) is at its limit until \(time(mark.until))"
                : "claude: switched from \(old) to \(new): \(old) was refused as a credential"
        }
        return new == preferred ? "claude: switched back from \(old) to \(new), the preferred one" : "claude: switched from \(old) to \(new)"
    }

    private static func snapshot(_ state: (using: String?, marks: [String: Mark])) -> Snapshot {
        Snapshot(using: state.using, marks: state.marks.mapValues { Snapshot.Marked(reason: $0.reason, until: $0.until) })
    }

    static func time(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

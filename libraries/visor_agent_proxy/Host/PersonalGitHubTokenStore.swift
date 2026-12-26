// Where the owner's personal GitHub token is kept (PersonalGitHubToken), and
// which credential the admin container's GitHub goes on with. The
// data-protection keychain alone: never the login keychain, which other
// processes of the user's may ask. While a token is kept it is the only
// credential: one that has ended, that GitHub turns down, or that can't be
// read is refused, saying so, never passed over for the shared sign-in's
// (the owner's Remove goes back to that).

import Foundation
import Synchronization
import VisorAgentProxy
import VisorProtocol
import VisorServer

public final class PersonalGitHubTokenStore: Sendable {
    /// Its name in the keychain. No name `agent-proxy secret-set` takes.
    public static let secret = AgentProxySettings.secretKey("admin/github/personal-token")

    enum Kept: Equatable, Sendable {
        case none
        case token(PersonalGitHubToken)
        /// The keychain didn't say, or what it holds isn't a token.
        case unreadable(String)
    }

    private struct State {
        var kept: Kept?
        var read = Date.distantPast
        /// How often in a row GitHub turned it down.
        var refusals = 0
        /// Not sent before this, once turned down.
        var retry = Date.distantPast
        /// Whether one request was let through since, to ask again.
        var asking = false
        var turnedDown: Bool { refusals > 0 }
    }

    /// How long a token GitHub turned down isn't sent: a minute, doubled
    /// each time it is turned down again, an hour at most. One request then
    /// asks whether it is good again. A revoked one sent at every request
    /// could have GitHub limit the owner's account.
    static func pause(after refusals: Int) -> TimeInterval { min(60 * Double(1 << min(max(refusals, 1) - 1, 6)), 3600) }

    private let store: (any SecretStore)?
    private let why: String
    private let state = Mutex(State())

    /// `store` is the protected one; nil, and why, for a build that has none.
    public init(_ store: (any SecretStore)?, why: String = "") {
        self.store = store
        self.why = why
    }

    /// As the keychain has it, asked again each minute.
    func kept(now: Date = Date()) -> Kept {
        state.withLock { state in
            if let kept = state.kept, abs(now.timeIntervalSince(state.read)) < 60 { return kept }
            let kept = read()
            // A failure to read is asked again at the next request.
            if case .unreadable = kept { state.kept = nil } else { state.kept = kept }
            state.read = now
            return kept
        }
    }

    private func read() -> Kept {
        // Not known to be none: a token kept by a build that can read it.
        guard let store else { return .unreadable(why) }
        switch store.lookup(Self.secret) {
        case .absent: return .none
        case .unreadable(let why): return .unreadable(why)
        case .found(let text):
            guard let token = try? JSONDecoder().decode(PersonalGitHubToken.self, from: Data(text.utf8)) else {
                return .unreadable("what is kept there isn't a token")
            }
            return .token(token)
        }
    }

    /// `token` kept in place of any before it, and read back.
    public func keep(_ token: PersonalGitHubToken) throws(PersonalGitHubToken.Refusal) {
        guard let store else { throw .init(description: "This build of Visor can't keep it safely: \(why).") }
        guard let data = try? JSONEncoder().encode(token) else { throw .init(description: "The token couldn't be kept.") }
        let text = String(decoding: data, as: UTF8.self)
        let done = state.withLock { state in
            store.set(Self.secret, text)
            state = State()
            return store.lookup(Self.secret) == .found(text)
        }
        guard done else { throw .init(description: "The keychain didn't keep the token.") }
    }

    /// Back to the shared sign-in. False when the keychain still has it.
    public func remove() -> Bool {
        guard let store else { return false }
        return state.withLock { state in
            store.set(Self.secret, nil)
            state = State()
            return store.lookup(Self.secret) == .absent
        }
    }

    /// The admin container's credential: the personal token while one is
    /// kept, or why it can't be used; the sign-in's (`signIn`) only without.
    public func credential(now: Date = Date(), signIn: @Sendable () async throws -> String) async throws -> AdminGitHub.Credential {
        switch kept(now: now) {
        case .none:
            return AdminGitHub.Credential(token: try await signIn(), name: Self.signInName)
        case .token(let token):
            guard !token.hasEnded(now) else { throw AdminGitHub.Unavailable(Self.ended(token)) }
            let may = state.withLock { state in
                guard state.turnedDown else { return true }
                guard now >= state.retry else { return false }
                // This one asks; the others wait for its answer.
                state.asking = true
                state.retry = now.addingTimeInterval(Self.pause(after: 1))
                return true
            }
            guard may else { throw AdminGitHub.Unavailable(Self.down) }
            return AdminGitHub.Credential(token: token.token, name: PersonalGitHubToken.name)
        case .unreadable(let why):
            throw AdminGitHub.Unavailable("the keychain didn't say whether a personal token is kept: \(why)")
        }
    }

    /// The shared sign-in's credential, as the trail calls it.
    public static let signInName = "shireworks"

    /// GitHub's answer to a request made with `credential`.
    public func answered(_ credential: AdminGitHub.Credential, status: Int, now: Date = Date()) {
        guard credential.name == PersonalGitHubToken.name else { return }
        state.withLock { state in
            // An answer to one replaced meanwhile says nothing of this one.
            guard case .token(let token)? = state.kept, token.token == credential.token else { return }
            // GitHub's own trouble (5xx) says nothing of the token.
            guard status < 500 else { return }
            guard status == 401 else {
                state.refusals = 0
                state.asking = false
                return
            }
            // Requests sent together count once.
            guard !state.turnedDown || state.asking else { return }
            state.asking = false
            state.refusals += 1
            state.retry = now.addingTimeInterval(Self.pause(after: state.refusals))
        }
    }

    /// As Settings says it; nil while none is kept (the sign-in's then).
    public func standing(now: Date = Date()) -> OwnerGitHubStanding? {
        switch kept(now: now) {
        case .none:
            return nil
        case .unreadable(let why):
            return OwnerGitHubStanding(acting: false, said: "the keychain didn't say whether a personal token is kept: \(why)")
        case .token(let token):
            let down = state.withLock { $0.turnedDown }
            let said = token.hasEnded(now) ? Self.ended(token)
                : down ? Self.down
                : "present, scope ok"
            return OwnerGitHubStanding(acting: !down && !token.hasEnded(now), login: token.login, said: said,
                                       credential: PersonalGitHubToken.name, until: token.endDay)
        }
    }

    private static let down = "GitHub turns the personal token down: paste a new one, or remove it, in Settings › Admin Container on the Mac"

    private static func ended(_ token: PersonalGitHubToken) -> String {
        "the personal token ended on \(token.endDay): paste a new one, or remove it, in Settings › Admin Container on the Mac"
    }

    /// The warning to tell the owner now, if one is due: each is given once,
    /// noted with the token. Read and noted in one go, so a token removed
    /// meanwhile isn't written back.
    public func warning(now: Date = Date()) -> String? {
        guard let store else { return nil }
        let told: (due: Int, token: PersonalGitHubToken)? = state.withLock { state in
            guard case .token(var token) = read(), let due = token.warningDue(now) else { return nil }
            // The ones before it are no news any more.
            token.warned = PersonalGitHubToken.warnings.filter { $0 >= due }
            guard let data = try? JSONEncoder().encode(token) else { return nil }
            let text = String(decoding: data, as: UTF8.self)
            store.set(Self.secret, text)
            guard store.lookup(Self.secret) == .found(text) else { return nil }
            state.kept = .token(token)
            state.read = now
            return (due, token)
        }
        guard let told else { return nil }
        guard told.due > 0 else { return "The admin container's GitHub token has ended. Paste a new one in Settings › Admin Container." }
        return "The admin container's GitHub token ends on \(told.token.endDay). Paste a new one in Settings › Admin Container."
    }
}

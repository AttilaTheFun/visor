// The owner's OpenRouter key, for the harnesses that run on OpenRouter in
// the Sessions container (docs/containers.md, "OpenRouter's key"): typed on
// this Mac, checked with OpenRouter, kept in the data-protection keychain
// alone, and put on each request by agent-proxy (OpenRouterGateway), so no
// agent sees it. Its text is never logged or said.

import Foundation
import Synchronization
import VisorAgentProxy
import VisorServer

/// What OpenRouter says of a key (`GET /api/v1/key`).
public struct OpenRouterKeyStatus: Equatable, Sendable {
    /// What the key may spend, and has left, in US dollars; nil: no limit.
    public let limit: Double?
    public let left: Double?
    /// How often the limit begins again ("monthly"); nil: never.
    public let resets: String?
    /// What it has spent in all.
    public let spent: Double

    /// Why a key isn't taken, in words for the owner.
    public struct Refusal: Error, Equatable, CustomStringConvertible {
        public let description: String

        public init(_ description: String) { self.description = description }
    }

    /// What was typed, as a key's text; before OpenRouter is asked.
    public static func key(_ typed: String) throws(Refusal) -> String {
        let key = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw Refusal("Paste a key first.") }
        guard key.hasPrefix("sk-or-"), key.utf8.count <= 512,
              key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw Refusal("That isn't an OpenRouter key (one begins with sk-or-).")
        }
        return key
    }

    /// The question: the key's own status, asked with it.
    public static func request(_ key: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/key")!)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        return request
    }

    /// OpenRouter's answer about a key: its status, or why it isn't taken.
    public static func read(status: Int, body: Data) throws(Refusal) -> OpenRouterKeyStatus {
        guard status != 401 else { throw Refusal("OpenRouter turned the key down: it is wrong, disabled or expired.") }
        guard status == 200, let answer = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let data = answer["data"] as? [String: Any], let spent = (data["usage"] as? NSNumber)?.doubleValue else {
            throw Refusal("OpenRouter couldn't be asked about the key (status \(status)). Try again.")
        }
        guard data["is_management_key"] as? Bool != true, data["is_provisioning_key"] as? Bool != true else {
            throw Refusal("That key can make and change other keys. Make an ordinary API key, for this alone.")
        }
        return OpenRouterKeyStatus(limit: (data["limit"] as? NSNumber)?.doubleValue, left: (data["limit_remaining"] as? NSNumber)?.doubleValue,
                                   resets: data["limit_reset"] as? String, spent: spent)
    }

    /// As Settings says it: "$3.20 spent of a $20.00 limit (monthly)".
    public var words: String {
        func dollars(_ amount: Double) -> String { "$" + String(format: "%.2f", amount) }
        guard let limit else { return "\(dollars(spent)) spent" }
        let used = left.map { limit - $0 } ?? spent
        return "\(dollars(max(used, 0))) spent of a \(dollars(limit)) limit" + (resets.map { " (\($0))" } ?? "")
    }

    /// Said beside a key that may spend without end.
    public static let noLimit = "This key has no spending limit. Any agent in the Sessions container can use it."
}

/// Where the key is kept, and whether it may be sent now.
public final class OpenRouterKeyStore: Sendable {
    /// Its name in the keychain. No name `agent-proxy secret-set` takes.
    public static let secret = AgentProxySettings.secretKey("openrouter/key")

    public enum Kept: Equatable, Sendable {
        case none
        case key(String)
        /// The keychain didn't say.
        case unreadable(String)
    }

    private struct State {
        /// The protected store, once there is one.
        var store: (any SecretStore)?
        var kept: Kept?
        var read = Date.distantPast
        var down = TurnedDown()
    }

    private let find: @Sendable () -> (store: (any SecretStore)?, why: String)
    private let state = Mutex(State())

    /// `find` gives the data-protection keychain, or why there's none now;
    /// asked again at each use until there is one.
    public init(_ find: @escaping @Sendable () -> (store: (any SecretStore)?, why: String)) { self.find = find }

    private func protected(_ state: inout State) -> (store: (any SecretStore)?, why: String) {
        if let store = state.store { return (store, "") }
        let found = find()
        state.store = found.store
        return found
    }

    /// As the keychain has it, asked again each minute, and at once after it
    /// didn't answer.
    private func kept(_ state: inout State, _ now: Date) -> Kept {
        if let kept = state.kept, abs(now.timeIntervalSince(state.read)) < 60 { return kept }
        let (found, why) = protected(&state)
        guard let store = found else { return .unreadable(why) }
        let kept: Kept = switch store.lookup(Self.secret) {
        case .absent: .none
        case .found(let key): .key(key)
        case .unreadable(let why): .unreadable(why)
        }
        if case .unreadable = kept { state.kept = nil } else { state.kept = kept }
        state.read = now
        return kept
    }

    public func kept(now: Date = Date()) -> Kept { state.withLock { kept(&$0, now) } }

    /// Whether OpenRouter turned the kept key down last.
    public var isTurnedDown: Bool { state.withLock { $0.down.isDown } }

    /// `key` kept in place of any before it, and read back: why not, or nil.
    public func keep(_ key: String) -> String? {
        state.withLock { state in
            let (found, why) = protected(&state)
            guard let store = found else { return "Visor can't keep it safely: \(why)." }
            store.set(Self.secret, key)
            state = State(store: store)
            return store.lookup(Self.secret) == .found(key) ? nil : "The keychain didn't keep the key."
        }
    }

    /// False when the keychain still has it.
    public func remove() -> Bool {
        state.withLock { state in
            guard let store = protected(&state).store else { return false }
            store.set(Self.secret, nil)
            state = State(store: store)
            return store.lookup(Self.secret) == .absent
        }
    }

    /// The key for a request now, or why none can go on.
    func key(now: Date = Date()) -> Result<String, OpenRouterCredential.Unavailable> {
        state.withLock { state in
            switch kept(&state, now) {
            case .none: .failure(.init(Self.none))
            case .unreadable(let why): .failure(.init("Visor can't read the OpenRouter key: \(why).", later: true))
            case .key(let key): state.down.maySend(now) ? .success(key) : .failure(.init(OpenRouterGateway.turnedDown))
            }
        }
    }

    static let none = "Visor has no OpenRouter key: add one in Visor's Settings › Sessions Container on the Mac."

    /// OpenRouter's answer to a request made with `key`.
    public func answered(_ key: String, taken: Bool, now: Date = Date()) {
        state.withLock { state in
            // An answer to one replaced meanwhile says nothing of this one.
            guard state.kept == .key(key) else { return }
            if taken { state.down.taken() } else { state.down.refused(now) }
        }
    }

    /// The gateway's credential.
    public var credential: OpenRouterCredential {
        OpenRouterCredential(key: { self.key() }, answered: { self.answered($0, taken: $1) })
    }
}

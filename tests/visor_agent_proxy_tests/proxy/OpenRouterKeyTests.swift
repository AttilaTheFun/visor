// The OpenRouter key: what's taken as one, what Settings says of it, where
// it's kept, and when it's sent.

import Foundation
import Synchronization
import Testing
@testable import VisorAgentProxy
@testable import VisorAgentProxyHost
import VisorServer

@Suite struct OpenRouterKeyTests {
    private static let key = "sk-or-v1-0123456789abcdef"

    @Test func onlyAnOrdinaryKeyIsTaken() throws {
        #expect(try OpenRouterKeyStatus.key("  \(Self.key)\n") == Self.key)
        for wrong in ["", "sk-ant-123", "sk-or-v1-a b", "sk-or-v1-a\r\nx: y"] {
            #expect(throws: OpenRouterKeyStatus.Refusal.self, "\(wrong)") { try OpenRouterKeyStatus.key(wrong) }
        }
        func read(_ status: Int, _ body: String) throws -> OpenRouterKeyStatus { try OpenRouterKeyStatus.read(status: status, body: Data(body.utf8)) }
        let limited = try read(200, #"{"data":{"label":"x","limit":20,"limit_remaining":16.8,"limit_reset":"monthly","usage":40.5,"is_management_key":false}}"#)
        #expect(limited.words == "$3.20 spent of a $20.00 limit (monthly)")
        let free = try read(200, #"{"data":{"limit":null,"limit_remaining":null,"usage":1.5}}"#)
        #expect(free.limit == nil && free.words == "$1.50 spent")
        for (status, body) in [(401, "{}"), (500, "{}"), (200, "nothing"), (200, #"{"data":{}}"#),
                               (200, #"{"data":{"usage":0,"is_management_key":true}}"#), (200, #"{"data":{"usage":0,"is_provisioning_key":true}}"#)] {
            #expect(throws: OpenRouterKeyStatus.Refusal.self, "\(status) \(body)") { try read(status, body) }
        }
    }

    @Test func withNoProtectedKeychainNothingIsKeptOrSent() {
        let store = OpenRouterKeyStore { (nil, "this build has no keychain group") }
        #expect(store.keep(Self.key)?.contains("no keychain group") == true)
        #expect(!store.remove())
        guard case .failure(let why) = store.key() else {
            Issue.record("a key from nowhere")
            return
        }
        #expect(why.later && why.description.contains("no keychain group"))
    }

    @Test func aKeyTurnedDownRestsAndOneRequestAsksAgain() {
        let secrets = MemorySecrets()
        let store = OpenRouterKeyStore { (secrets, "") }
        let now = Date()
        #expect(store.key(now: now) == .failure(.init(OpenRouterKeyStore.none)))
        #expect(store.keep(Self.key) == nil)
        #expect(store.key(now: now) == .success(Self.key))
        store.answered("sk-or-v1-another", taken: false, now: now)
        #expect(!store.isTurnedDown, "an answer to another key")
        store.answered(Self.key, taken: false, now: now)
        store.answered(Self.key, taken: false, now: now)
        #expect(store.isTurnedDown)
        #expect(store.key(now: now.addingTimeInterval(30)) == .failure(.init(OpenRouterGateway.turnedDown)))
        #expect(store.key(showsKey: false, now: now.addingTimeInterval(61)) == .failure(.init(OpenRouterGateway.turnedDown)),
                "one whose answer shows nothing of the key doesn't ask, nor takes the turn of the one that does")
        #expect(store.key(now: now.addingTimeInterval(61)) == .success(Self.key), "one asks")
        #expect(store.key(now: now.addingTimeInterval(61)) == .failure(.init(OpenRouterGateway.turnedDown)), "the others wait")
        store.answered(Self.key, taken: true, now: now.addingTimeInterval(62))
        #expect(store.key(now: now.addingTimeInterval(62)) == .success(Self.key))
        // Replaced while it's down: the new one is sent at once.
        store.answered(Self.key, taken: false, now: now)
        #expect(store.keep(Self.key + "0") == nil)
        #expect(store.key(now: now) == .success(Self.key + "0"))
        #expect(store.remove() && store.kept() == .none)
    }
}

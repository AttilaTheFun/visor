// The owner's personal GitHub token (PersonalGitHubToken): which are taken,
// where one is kept, what goes on with it, and when the owner is told of
// its end.

import Foundation
import Synchronization
import Testing
import VisorAgentProxy
@testable import VisorAgentProxyHost
import VisorServer

/// A keychain that doesn't answer.
private final class Unanswering: SecretStore {
    func get(_ key: String) -> String? { nil }
    func set(_ key: String, _ value: String?) {}
    func lookup(_ key: String) -> SecretLookup { .unreadable("locked") }
}

@Suite struct PersonalGitHubTokenTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func token(_ text: String = "ghp_personal", days: Double) -> PersonalGitHubToken {
        PersonalGitHubToken(token: text, login: "owner", account: 1, until: now.timeIntervalSince1970 + days * 86400)
    }

    private func check(status: Int = 200, scopes: String? = "repo, workflow", ends: String? = "2027-03-01 09:30:00 UTC", account: Int = 1,
                       typed: Date? = nil) throws(PersonalGitHubToken.Refusal) -> PersonalGitHubToken {
        try PersonalGitHubToken.checked("ghp_personal", status: status, header: { name in
            switch name {
            case "X-OAuth-Scopes": scopes
            case "GitHub-Authentication-Token-Expiration": ends
            default: nil
            }
        }, body: Data(#"{"login":"owner","id":\#(account)}"#.utf8), owner: 1, typed: typed, now: now)
    }

    private func refused(_ body: () throws(PersonalGitHubToken.Refusal) -> Void) -> PersonalGitHubToken.Refusal? {
        do { try body() } catch { return error }
        return nil
    }

    @Test func onlyAClassicTokenIsAskedAbout() throws {
        #expect(try PersonalGitHubToken.classic(" ghp_abc123\n") == "ghp_abc123")
        #expect(refused { () throws(PersonalGitHubToken.Refusal) in _ = try PersonalGitHubToken.classic("github_pat_abc") }?
            .description.contains("fine-grained") == true)
        for other in ["", "gho_abc", "ghs_abc", "ghp_a b", "ghp_a\r\nX: y"] {
            #expect(refused { () throws(PersonalGitHubToken.Refusal) in _ = try PersonalGitHubToken.classic(other) } != nil, "\(other)")
        }
    }

    @Test func itIsTheOwnersWithItsScopesAndAnEnd() throws {
        let taken = try check()
        #expect(taken.login == "owner" && taken.until == 1_803_893_400)
        #expect(try check(ends: "2027-03-01 01:30:00 -0800").until == 1_803_893_400)
        #expect(!"\(taken) \(String(reflecting: taken))".contains("ghp_"), "its text is never said")
        #expect(refused { () throws(PersonalGitHubToken.Refusal) in _ = try check(account: 2) }?.description.contains("not the account") == true)
        #expect(refused { () throws(PersonalGitHubToken.Refusal) in _ = try check(scopes: "repo") }?.description.contains("workflow scope") == true)
        #expect(refused { () throws(PersonalGitHubToken.Refusal) in _ = try check(scopes: nil) }?.description.contains("repo and workflow") == true)
        #expect(refused { () throws(PersonalGitHubToken.Refusal) in _ = try check(status: 401) }?.description.contains("turned the token down") == true)
        #expect(refused { () throws(PersonalGitHubToken.Refusal) in _ = try check(ends: "2027-01-01 00:00:00 UTC") }?.description.contains("passed") == true)
        #expect(refused { () throws(PersonalGitHubToken.Refusal) in _ = try check(ends: "soon") }?.asksEnd == false)
        // GitHub names no end: asked of the owner, then taken as typed.
        #expect(refused { () throws(PersonalGitHubToken.Refusal) in _ = try check(ends: nil) }?.asksEnd == true)
        #expect(try check(ends: nil, typed: now.addingTimeInterval(60)).until == 1_800_000_060)
    }

    @Test func whileOneIsKeptTheSignInIsNeverUsed() async throws {
        let secrets = MemorySecrets()
        let store = PersonalGitHubTokenStore { (secrets, "") }
        func name(_ now: Date) async throws -> String { try await store.credential(now: now) { "gho_signin" }.name }
        #expect(try await name(now) == "shireworks" && store.standing(now: now) == nil)
        try store.keep(token(days: 30))
        #expect(try await name(now) == "personal token", "taken at once")
        #expect(store.standing(now: now)?.acting == true && store.standing(now: now)?.until == token(days: 30).endDay)
        await #expect(throws: AdminGitHub.Unavailable.self) { try await name(now.addingTimeInterval(30 * 86400)) }
        #expect(store.standing(now: now.addingTimeInterval(30 * 86400))?.acting == false)
        // GitHub turns it down: said, and for a while nothing is sent, neither
        // it nor the sign-in's; then one request asks again.
        let sent = try await store.credential(now: now) { "gho_signin" }
        store.answered(sent, status: 401, now: now)
        store.answered(sent, status: 401, now: now)
        #expect(store.standing(now: now)?.acting == false)
        await #expect(throws: AdminGitHub.Unavailable.self) { try await name(now.addingTimeInterval(59)) }
        let again = now.addingTimeInterval(60)
        #expect(try await name(again) == "personal token", "two sent together were one refusal")
        await #expect(throws: AdminGitHub.Unavailable.self, "one asks, the others wait") { try await name(again) }
        store.answered(sent, status: 401, now: again)
        await #expect(throws: AdminGitHub.Unavailable.self) { try await name(again.addingTimeInterval(119)) }
        #expect(try await name(again.addingTimeInterval(120)) == "personal token", "twice as long")
        #expect(PersonalGitHubTokenStore.pause(after: 50) == 3600)
        store.answered(sent, status: 502)
        #expect(store.standing(now: now)?.acting == false, "GitHub's own trouble says nothing of it")
        store.answered(sent, status: 200)
        #expect(store.standing(now: now)?.acting == true)
        #expect(store.remove() && store.standing(now: now) == nil)
        #expect(try await name(now) == "shireworks")
        #expect(secrets.get(PersonalGitHubTokenStore.secret) == nil)
    }

    /// Not known to be none: refused, never the sign-in's instead.
    @Test func anUnreadableKeychainOrNoneIsNoFallback() async {
        for store in [PersonalGitHubTokenStore { (Unanswering(), "") }, PersonalGitHubTokenStore { (nil, "signed ad hoc") }] {
            await #expect(throws: AdminGitHub.Unavailable.self) { try await store.credential { "gho_signin" } }
            #expect(store.standing()?.acting == false)
            #expect(throws: PersonalGitHubToken.Refusal.self) { try store.keep(token(days: 30)) }
            #expect(!store.remove())
        }
        #expect(AgentProxySettings.importableName("admin/github/personal-token") == nil, "set in Settings alone, where it is checked")
    }

    /// The account's name is asked for as an agent starts: that takes no
    /// request's turn to ask GitHub again, and says GitHub isn't to be asked.
    @Test func knowingItTakesNoTurn() async throws {
        let secrets = MemorySecrets()
        let store = PersonalGitHubTokenStore { (secrets, "") }
        #expect(await store.known(now: now) { "gho_signin" }?.credential.name == "shireworks")
        #expect(await store.known(now: now) { throw AdminGitHub.Unavailable("signed out") } == nil)
        try store.keep(token(days: 30))
        let sent = try await store.credential(now: now) { "gho_signin" }
        #expect(await store.known(now: now) { "gho_signin" }?.turnedDown == false)
        store.answered(sent, status: 401, now: now)
        let again = now.addingTimeInterval(60)
        for _ in 0..<3 {
            let known = await store.known(now: again) { "gho_signin" }
            #expect(known?.turnedDown == true && known?.credential.token == "ghp_personal")
        }
        #expect(try await store.credential(now: again) { "gho_signin" }.name == "personal token", "the turn is still there")
        #expect(await store.known(now: now.addingTimeInterval(30 * 86400)) { "gho_signin" } == nil, "ended: never the sign-in's")
    }

    /// A keychain that didn't answer at launch is asked again: no restart.
    @Test func aStoreNotThereAtFirstIsFoundLater() async throws {
        let secrets = MemorySecrets(), there = Mutex(false)
        let store = PersonalGitHubTokenStore { there.withLock { $0 } ? (secrets, "") : (nil, "it didn't answer") }
        await #expect(throws: AdminGitHub.Unavailable.self) { try await store.credential(now: now) { "gho_signin" } }
        #expect(throws: PersonalGitHubToken.Refusal.self) { try store.keep(token(days: 30)) }
        there.withLock { $0 = true }
        #expect(try await store.credential(now: now) { "gho_signin" }.name == "shireworks")
        try store.keep(token(days: 30))
        #expect(try await store.credential(now: now) { "gho_signin" }.name == "personal token")
    }

    @Test func theOwnerIsToldOnceAtEachStep() throws {
        let secrets = MemorySecrets()
        let store = PersonalGitHubTokenStore { (secrets, "") }
        #expect(store.warning(now: now) == nil)
        try store.keep(token(days: 20))
        func warned(_ day: Double) -> Bool { store.warning(now: now.addingTimeInterval(day * 86400)) != nil }
        #expect(!warned(5) && warned(6.5) && !warned(7), "14 days before, once")
        #expect(warned(17.5) && !warned(18), "3 days before, once")
        #expect(store.warning(now: now.addingTimeInterval(21 * 86400))?.contains("has ended") == true && !warned(22))
        // Off until its end: told that alone.
        try store.keep(token(days: 20))
        #expect(warned(21) && !warned(21.5))
        // Removed meanwhile: not written back.
        try store.keep(token(days: 1))
        #expect(store.remove() && !warned(0.5) && store.standing(now: now) == nil)
    }
}

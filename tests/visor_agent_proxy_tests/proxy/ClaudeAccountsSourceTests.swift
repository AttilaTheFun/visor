// The Claude accounts as agent-proxy's host reads them from the server's
// secrets (ClaudeAccountsSource): the legacy single credential as `default`,
// the named ones after it, the active one first, failover on by default
// with two or more and off when set so; and how they stand written for the
// server, names alone. The tokens are made-up strings.

import Foundation
import Testing
@testable import VisorAgentProxy
@testable import VisorAgentProxyHost
import VisorServer

@Suite struct ClaudeAccountsSourceTests {
    private static let legacy = "sk-ant-oat01-fake-legacy-token"
    private static let work = "sk-ant-oat01-fake-work-token"

    @Test func theLegacyCredentialIsDefaultAndTheActiveOneComesFirst() {
        let secrets = MemorySecrets()
        let source = ClaudeAccountsSource(secrets: secrets, every: 0)
        #expect(source.given().credentials.isEmpty)
        secrets.set("agent-proxy/claude/oauth-token", Self.legacy)
        var given = source.given()
        #expect(given.credentials == [.init(name: "default", token: Self.legacy)])
        #expect(!given.failover, "one alone: nothing to fail over to")
        secrets.set("agent-proxy/claude/oauth-token/work", Self.work)
        ClaudeAccounts(names: ["work"]).keep(in: secrets)
        given = source.given()
        #expect(given.credentials.map(\.name) == ["default", "work"])
        #expect(given.failover, "on by default with two")
        ClaudeAccounts(names: ["work"], active: "work", failover: false).keep(in: secrets)
        given = source.given()
        #expect(given.credentials.map(\.name) == ["work", "default"], "the active one first")
        #expect(!given.failover)
        // A name listed without a token is passed over.
        ClaudeAccounts(names: ["work", "gone"], active: "gone").keep(in: secrets)
        #expect(source.given().credentials.map(\.name) == ["default", "work"])
        #expect(!String(describing: ClaudeAccounts.kept(in: secrets)).contains("sk-ant"), "the index has names alone")
    }

    @Test func howTheyStandIsWrittenByNameAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-accounts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let secrets = MemorySecrets()
        secrets.set("agent-proxy/claude/oauth-token", Self.legacy)
        secrets.set("agent-proxy/claude/oauth-token/work", Self.work)
        ClaudeAccounts(names: ["work"]).keep(in: secrets)
        let file = ClaudeAccountsReport.file(in: folder)
        let lines = Lines()
        let pool = ClaudeAccountsSource(secrets: secrets, every: 0).pool(report: file, log: { lines.add($0) })
        let chosen = try #require(pool.choose())
        #expect(chosen.name == "default")
        let reset = Date().addingTimeInterval(1800)
        pool.limited(chosen, until: reset)
        #expect(pool.next(after: chosen)?.name == "work")
        let report = ClaudeAccountsReport.read(at: file)
        #expect(report.using == "work")
        #expect(report.mark("default")?.state == .limited)
        #expect(report.mark("default")?.until == reset.timeIntervalSince1970)
        let written = try String(contentsOf: file, encoding: .utf8)
        #expect(!written.contains("sk-ant") && !lines.all.contains { $0.contains("sk-ant") }, "\(written) \(lines.all)")
        // A new token for the name: its mark is gone.
        secrets.set("agent-proxy/claude/oauth-token", "sk-ant-oat01-fake-legacy-again")
        #expect(pool.choose()?.name == "default")
        #expect(ClaudeAccountsReport.read(at: file).mark("default") == nil)
    }
}

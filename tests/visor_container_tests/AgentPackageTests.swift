// Claude Code and Codex fetched for the containers (AgentPackageStore)
// against a stand-in registry with a key of its own: what's signed and whole
// is there once it has said its version, and anything else leaves nothing.

import Crypto
import Foundation
import Synchronization
import Testing
@testable import VisorContainerCore

@Suite final class AgentPackageTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("agents-\(UUID().uuidString)", isDirectory: true)
    private let registry = StandInRegistry()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func store(free: Int64? = nil, keys: [String: String]? = nil) -> AgentPackageStore {
        AgentPackageStore(root: root, source: registry, registry: StandInRegistry.address, keys: keys ?? registry.keys, free: { _ in free })
    }

    /// Everything under the root, by its path there.
    private var left: [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []).sorted()
    }

    private func words(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

    private func refusal(_ package: AgentPackage = .claude, _ version: String = "2.1.400", store: AgentPackageStore? = nil,
                         says: String = "2.1.400 (Claude Code)") async -> AgentPackageError? {
        do {
            try await (store ?? self.store()).fetch(package, version) { _ in says }
            return nil
        } catch { return error as? AgentPackageError }
    }

    @Test func aSignedPackageIsThereOnceItSaysItsVersion() async throws {
        registry.publish(.claude, "2.1.400", [("claude", "the program", 0o755), ("LICENSE.md", "words", 0o644)])
        let store = store(), root = root, asked = Mutex<[String]>([])
        let newest = try await store.newest(.claude)
        #expect(newest == "2.1.400")
        try await store.fetch(.claude, "2.1.400") { path in
            asked.withLock { $0.append(path) }
            #expect(store.versions(.claude) == [], "not offered before it has run")
            let words = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            #expect(words == "the program")
            return "2.1.400 (Claude Code)\n"
        }
        #expect(asked.withLock { $0.count } == 1)
        #expect(store.versions(.claude) == ["2.1.400"])
        #expect(left == ["claude", "claude/2.1.400", "claude/2.1.400/LICENSE.md", "claude/2.1.400/claude"])
        #expect(!FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("claude/2.1.400/LICENSE.md").path))

        // There already: nothing is asked of the registry.
        let before = registry.asked
        try await store.fetch(.claude, "2.1.400") { _ in "" }
        #expect(registry.asked == before)
    }

    /// Codex is a version of its one package, and all of it is kept.
    @Test func codexKeepsItsOwnToolsBesideIt() async throws {
        let vendor = "vendor/aarch64-unknown-linux-musl/"
        registry.publish(.codex, "0.200.10", [(vendor + "bin/codex", "codex", 0o755), (vendor + "codex-path/rg", String(repeating: "r", count: 1500), 0o755)])
        let store = store()
        try await store.fetch(.codex, "0.200.10") { _ in "codex-cli 0.200.10" }
        #expect(words("codex/0.200.10/" + vendor + "codex-path/rg")?.count == 1500)
        #expect(store.program(.codex, "0.200.10").path.hasSuffix("/codex/0.200.10/vendor/aarch64-unknown-linux-musl/bin/codex"))
    }

    @Test func whatIsNotSignedLeavesNothing() async throws {
        let good: [(String, String, Int)] = [("claude", "the program", 0o755)]
        registry.publish(.claude, "2.1.400", good)
        #expect(await refusal(store: store(keys: ["another": registry.keys.values.first!])) == .unknownKey)
        #expect(await refusal(store: store(keys: [StandInRegistry.keyID: P256.Signing.PrivateKey().publicKey.derRepresentation.base64EncodedString()])) == .badSignature)
        #expect(!registry.asked.contains { $0.hasSuffix(".tgz") }, "not even downloaded")

        // An older version's own answer and signature, given for this one.
        registry.publish(.claude, "2.1.399", good)
        registry.answer("2.1.400", as: "2.1.399")
        #expect(await refusal() == .badSignature)

        registry.publish(.claude, "2.1.400", good)
        registry.swapFile(of: "2.1.400", for: Data("something else".utf8))
        #expect(await refusal() == .wrongFile)
        #expect(left == ["claude"])
    }

    @Test(arguments: ["../out", "package/../../out", "/etc/out", "package//out", "package/./out", "elsewhere/out", "package", "package/a\\b", "package/caf\u{e9}"])
    func aPathThatLeadsElsewhereIsRefused(_ path: String) async {
        registry.publish(.claude, "2.1.400", archive: Tar.file("package/claude", "x", 0o755) + Tar.file(path, "x", 0o644) + Tar.end)
        #expect(await refusal() == .refusedEntry(path))
        #expect(left == ["claude"])
    }

    /// Links (hard and symbolic), devices, folders, extended headers; a file twice.
    @Test func onlyPlainFilesAreTaken() async {
        for kind in "123456xgLK" {
            registry.publish(.claude, "2.1.400", archive: Tar.file("package/claude", "", 0o755, kind: kind, link: "/bin/sh") + Tar.end)
            #expect(await refusal() == .refusedEntry("package/claude"), "\(kind)")
        }
        let twice = Tar.file("package/claude", "x", 0o755)
        registry.publish(.claude, "2.1.400", archive: twice + twice + Tar.end)
        #expect(await refusal() == .refusedEntry("package/claude"))
        #expect(left == ["claude"])
    }

    @Test func aBrokenOrWrongPackageLeavesNothing() async {
        let whole = Tar.file("package/claude", String(repeating: "x", count: 3000), 0o755)
        registry.publish(.claude, "2.1.400", archive: whole.prefix(1024))
        #expect(await refusal() == .brokenArchive, "ends in a file")
        registry.publish(.claude, "2.1.400", archive: whole)
        #expect(await refusal() == .brokenArchive, "no end")
        var changed = whole
        changed[100] ^= 1
        registry.publish(.claude, "2.1.400", archive: changed + Tar.end)
        #expect(await refusal() == .brokenArchive, "its header's sum")
        registry.publish(.claude, "2.1.400", [("claude", "x", 0o644)])
        #expect(await refusal() == .noProgram, "not executable")
        registry.publish(.claude, "2.1.400", [("claude", "x", 0o755)])
        #expect(await refusal(says: "2.1.4001 (Claude Code)") == .saysAnother("2.1.4001 (Claude Code)"))
        #expect(await refusal(says: "") == .saysAnother(""))
        await #expect(throws: CancellationError.self) { try await self.store().fetch(.claude, "2.1.400") { _ in throw CancellationError() } }
        #expect(left == ["claude"])
    }

    @Test func aPackageBiggerThanTheLimitIsRefused() async throws {
        let archive = try Tar.gzip(Tar.file("package/claude", String(repeating: "x", count: 3000), 0o755) + Tar.end)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("a.tgz")
        try archive.write(to: file)
        await #expect(throws: AgentPackageError.tooBig) { try await AgentPackageArchive.unpack(file, into: self.root, limit: 2999) }
        try await AgentPackageArchive.unpack(file, into: root, limit: 3000)
    }

    @Test func thereHasToBeRoom() async {
        registry.publish(.claude, "2.1.400", [("claude", "x", 0o755)])
        guard case .noRoom(_, 1_000_000_000) = await refusal(store: store(free: 1_000_000_000)) else { Issue.record("taken"); return }
        #expect(!registry.asked.contains { $0.hasSuffix(".tgz") })
        #expect(await refusal(store: store(free: 100_000_000_000)) == nil)
    }

    @Test func aVersionIsThreeNumbersAlone() async {
        for version in ["", "latest", "1.2", "1.2.3.4", "1.2.3-beta", "../1.2.3", "1.2.x", "1.2.١"] {
            #expect(await refusal(.claude, version) == .notAVersion(version))
        }
        #expect(registry.asked == [])
        #expect(AgentPackage.isNewer("2.1.10", than: "2.1.9") && !AgentPackage.isNewer("2.1.9", than: "2.1.9") && !AgentPackage.isNewer("2.1.9", than: "2.2.0"))
    }

    /// At a start: what a fetch broken off left goes, and versions no longer
    /// wanted; nothing Visor didn't put there.
    @Test func tidyingKeepsWhatIsWanted() async throws {
        let store = store()
        for version in ["2.1.9", "2.1.10", "2.1.11"] {
            registry.publish(.claude, version, [("claude", "x", 0o755)])
            try await store.fetch(.claude, version) { _ in version }
        }
        let home = root.appendingPathComponent("claude")
        try Data("half".utf8).write(to: home.appendingPathComponent(AgentPackageStore.partial + "1.tgz"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent(AgentPackageStore.partial + "1"), withIntermediateDirectories: true)
        try Data().write(to: home.appendingPathComponent("notes.txt"))
        #expect(store.versions(.claude) == ["2.1.11", "2.1.10", "2.1.9"])
        await store.tidy(.claude, keeping: ["2.1.11", "2.1.9"])
        let names = try FileManager.default.contentsOfDirectory(atPath: home.path).sorted()
        #expect(names == ["2.1.11", "2.1.9", "notes.txt"])
    }
}

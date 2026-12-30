// The upgrade from sessions.json to server.sqlite, on a file of the shape a
// server of 0.73 writes: every key a session there can have, the recent
// ones too (a compacted context, an OpenRouter session, one in the Sessions
// container, one moved to a runner, a queue, pins in messages.sqlite), with
// made-up content. Imported, everything read back field by field; imported
// again, nothing changes; and sessions.json left as 0.73 finds it, for a
// downgrade.

import Foundation
import MessageCache
import SwiftSQL
import Synchronization
@testable import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

/// What the server logged.
private final class MigrationLog: Sendable {
    private let lines = Mutex<[String]>([])
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
}

extension ServerTests {
@Suite @MainActor final class SessionsJSONMigrationTests {
    private var root: URL!
    private var servers: [VisorServer] = []
    private let logged = MigrationLog()

    init() async throws {
        TestPlatform.install()
        var platform = ServerPlatform.current
        let logged = logged
        platform.log = { logged.add($0) }
        ServerPlatform.current = platform
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-sessions-migration-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
    }

    isolated deinit {
        for server in servers { server.stop() }
        ServerCache.shared = .inMemory()
        try? FileManager.default.removeItem(at: root)
    }

    private func launch() -> VisorServer {
        let server = VisorServer(port: 7949)
        servers.append(server)
        return server
    }

    private func file(_ name: String) -> URL { root.appendingPathComponent(name) }

    private func reader() throws -> SessionStore { try SessionStore(path: VisorServer.storeURL.path) }

    // MARK: The fixture

    /// A session with every key a native Claude session keeps: its context
    /// compacted (contextCompacted, no contextUsed until the next request),
    /// two messages queued with their files and origins, a branch of
    /// another session, tasks in the background, mail both ways.
    private static let compacted = #"""
        {"info":{"id":"compacted","agent":"claude","route":"ori","cwd":"/tmp/fixture/compacted","title":"Compacted","busy":true,"ended":false,
          "skipPermissions":false,"archived":false,"resumeCommand":"cd /tmp/fixture/compacted && ori claude -- --resume conv-c",
          "model":"opus","reportedModel":"claude-opus-fixture","modelAsked":true,"modelRefused":"no access to opus","wrapperVersion":"0.15.0","effort":"high","contextLimit":200000,"contextCompacted":151234,
          "usage":{"input":9000,"cached":7000,"output":1200,"cost":1.5},"queued":["First queued","Second queued"],
          "delivered":["Already sent"],"created":1764000000.25,"preview":"The reply","updated":1764000500.5,"goal":"Finish the fixture",
          "loopWake":1764003600,"loopCron":"*/30 * * * *",
          "background":[{"id":"t1","kind":"tasks","label":"Tasks","running":true,"tasks":[{"title":"One","state":"done"},{"title":"Two","state":"active"}]}],
          "turn":{"phase":"responding"},"memory":2097152,"otherBranch":"p-other","agentState":"running","system":"macos",
          "parent":"archived","origin":"branch",
          "side":[{"id":"q1","question":"Which one?","answer":"This one.","asked":1764000100.5},{"id":"q2","question":"And?","failure":"Ended","asked":1764000200.5}],
          "subagents":[{"id":"sa1","description":"Look around","type":"Explore","running":true}],
          "mcp":[{"name":"gh","on":true},{"name":"visor","on":false}],"unreadMail":1,"mailChanged":1764000300.75,"notifications":false,
          "notificationsOff":["turn","custom"],"notification":{"id":"n1","text":"Hourly: the fixture","at":1764000400.5},
          "turnOrigin":"mail","continuedFrom":"archived","placement":"host"},
         "entries":[{"id":"u1","role":"user","text":"Look at this","activities":[],"images":["/tmp/fixture/shot.png"],"imageSizes":[{"width":640,"height":480}]},
                    {"id":"t1","role":"tool","text":"listing","activities":[],"toolName":"tool_result","images":[],"imageSizes":[]},
                    {"id":"r1","role":"assistant","text":"The reply","activities":["Ran ls"],"toolName":"Bash","images":[],"imageSizes":[]}],
         "resumeID":"conv-c","shape":2,"interrupted":false,"shownPrompts":["p1","p2"],"notice":"Compacted earlier",
         "queuedImages":[[],["/tmp/fixture/queued.png"]],"queuedOrigins":["user","mail"],
         "reportedUsage":{"input":8000,"cached":6000,"output":1000,"cost":1.25},"head":"p2","leaf":"r1-uuid","otherBranch":"p-other",
         "branchKept":true,"watchedSubagents":["sa1"],"closedSubagents":["sa0"],"mcpSwitched":{"visor":false},
         "mailbox":{"inbox":[{"id":"m1","from":{"server":"s1","serverName":"Fixture","session":"container","sessionName":"Container"},
                              "to":{"server":"s1","serverName":"Fixture","session":"compacted","sessionName":"Compacted"},
                              "text":"A note","sent":1764000290.5,"state":"delivered","changed":1764000290.5}],
                    "outbox":[{"id":"m2","from":{"server":"s1","serverName":"Fixture","session":"compacted","sessionName":"Compacted"},
                               "to":{"server":"s2","serverName":"Elsewhere","session":"far","sessionName":"Far"},
                               "text":"A reply","sent":1764000295.5,"state":"failed","changed":1764000296.5,"problem":"Not reached"}]}}
        """#

    /// One kept under OpenRouter, whose harness 0.74 dropped: it opens, as
    /// an agent no longer available.
    private static let openrouter = #"""
        {"info":{"id":"openrouter","agent":"openrouter","cwd":"/tmp/fixture/openrouter","title":"OpenRouter","busy":false,"ended":false,
          "skipPermissions":true,"archived":false,"model":"example/model","created":1764000010.5,"queued":[],"delivered":[],
          "background":[],"side":[],"subagents":[],"mcp":[],"unreadMail":0,"notifications":true,"agentState":"stopped","system":"macos","actsAsOwner":true},
         "entries":[{"id":"o1","role":"user","text":"Hi","activities":[],"images":[],"imageSizes":[]}],"resumeID":"conv-o","shape":2}
        """#

    /// One in the computer's Sessions container.
    private static let container = #"""
        {"info":{"id":"container","agent":"claude","cwd":"/workspaces/fixture","title":"Container","busy":false,"ended":false,
          "skipPermissions":true,"archived":false,"created":1764000020.5,"queued":[],"delivered":[],"background":[],"side":[],
          "subagents":[],"mcp":[],"unreadMail":0,"notifications":true,"system":"linux","inContainer":true,"placement":"container","adminContainer":true,
          "adminPlacement":{"id":"p1","session":"container","title":"Container","movedBy":"a signed-in client","at":1764000022,"state":"inside"},
          "contextUsed":4200,"contextLimit":1000000,"boxBytes":2500000000,
          "turnOrigin":"user"},
         "entries":[],"resumeID":"conv-k","shape":2,"heldByContainer":true,"toldOfDisk":"visor-sessions",
         "wakeUps":[{"id":"w-0a1b2c","text":"Look at CI","due":820000000,"every":600,"remaining":3}]}
        """#

    /// One moved to a runner, driven there by agent-wrapper.
    private static let moved = #"""
        {"info":{"id":"moved","agent":"claude","cwd":"/work/fixture","title":"Moved","busy":false,"ended":false,"skipPermissions":true,
          "archived":false,"created":1764000030.5,"queued":["For the runner"],"delivered":[],"background":[],"side":[],"subagents":[],
          "mcp":[],"unreadMail":0,"notifications":true,"placement":"runner","system":"linux"},
         "entries":[],"resumeID":"conv-m","shape":2,"queuedImages":[[]],"queuedOrigins":["system"],"driven":true,"moreBefore":true,"follows":"row-0",
         "move":{"agent":"runner-agent","session":"moved","title":"Moved","model":"sonnet","effort":"medium","resume":"conv-m",
                 "cwd":"/tmp/fixture/moved","sources":[{"repository":"https://example.com/fixture.git","ref":"main","name":"fixture"}],
                 "runsOn":"runner-1","workingDirectory":"/work/fixture","conversation":"conv-m2","skipPermissions":true}}
        """#

    /// An archived Codex session that Super Compact continued, run in a
    /// container of its own by a server of 0.49 or before.
    private static let archived = #"""
        {"info":{"id":"archived","agent":"codex","cwd":"/tmp/fixture/archived","title":"Archived","busy":false,"ended":false,
          "skipPermissions":true,"archived":true,"resumeCommand":"codex resume conv-a","created":1763990000.5,"queued":[],"delivered":[],
          "background":[],"side":[],"subagents":[],"mcp":[],"unreadMail":0,"notifications":true,"agentState":"stopped",
          "container":{"id":"lease-1","image":"example/image:1","size":{"cpus":2,"memoryBytes":4294967296,"diskBytes":10737418240}},
          "continuedAs":"compacted"},
         "entries":[],"resumeID":"conv-a","shape":2}
        """#

    /// One a load would act on (an agent left under its host, an orphan's
    /// pid, a fork to copy, an approval waiting): only imported, into a
    /// store apart, never launched.
    private static let elsewhere = #"""
        {"info":{"id":"elsewhere","agent":"claude","cwd":"/tmp/fixture/elsewhere","title":"Elsewhere","busy":true,"ended":false,
          "skipPermissions":false,"archived":false,"created":1764000040.5,"queued":[],"delivered":[],"background":[],"side":[],
          "subagents":[],"mcp":[],"unreadMail":0,"notifications":true,"pendingApproval":{"id":"ap1","tool":"Bash","summary":"rm -r build"}},
         "entries":[],"resumeID":"conv-e","shape":2,"interrupted":true,"agentPID":2147480001,
         "host":{"socket":"/tmp/fixture/elsewhere.sock","line":7,"carried":{"turn":"t9"},"ownToken":true,"jwt":true},
         "fork":{"from":"compacted","at":"r1"}}
        """#

    /// Pinned in messages.sqlite by 0.73 (the archived one can't be).
    private static let pins = ["compacted", "moved", "archived"]

    private static func sessionsJSON(_ sessions: [String]) -> String { "[" + sessions.joined(separator: ",\n") + "]" }

    /// What a launch reads: all but the one only imported.
    private static let launched = sessionsJSON([archived, compacted, openrouter, container, moved])

    private static let everything = sessionsJSON([archived, compacted, openrouter, container, moved, elsewhere])

    /// messages.sqlite with 0.73's pins table, as ServerCache.
    private func cacheWithPins() throws {
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        _ = MessageCache.open(named: "messages", in: cache)
        let values = Self.pins.map { "('\($0)')" }.joined(separator: ", ")
        try Database(path: cache.appendingPathComponent("messages.sqlite").path).execute(
            #"CREATE TABLE "pins" ("session" TEXT PRIMARY KEY NOT NULL); INSERT INTO pins VALUES "# + values)
        ServerCache.shared = MessageCache.open(named: "messages", in: cache)
    }

    // MARK: Comparing

    /// Where `actual` differs from `expected` (every key `expected` has,
    /// `skipping` aside; arrays element by element), as paths.
    private func differences(_ actual: Any?, _ expected: Any, at path: String = "", skipping: Set<String> = []) -> [String] {
        switch expected {
        case let object as [String: Any]:
            guard let actual = actual as? [String: Any] else { return ["\(path): not an object"] }
            return object.keys.sorted().filter { !skipping.contains($0) }.flatMap {
                differences(actual[$0], object[$0]!, at: path + "." + $0, skipping: skipping)
            }
        case let array as [Any]:
            guard let actual = actual as? [Any] else { return ["\(path): not an array"] }
            guard actual.count == array.count else { return ["\(path): \(actual.count) elements, not \(array.count)"] }
            return zip(actual, array).enumerated().flatMap { differences($1.0, $1.1, at: "\(path)[\($0)]", skipping: skipping) }
        default:
            guard let actual else { return ["\(path): missing"] }
            return "\(actual)" == "\(expected)" ? [] : ["\(path): \(actual), not \(expected)"]
        }
    }

    private static func objects(_ text: String) throws -> [[String: Any]] {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
    }

    /// The fixture has every key there is: each stored property of
    /// SessionInfo and StoredSession is in one of its sessions, but those
    /// never kept (`turn`) or kept as another (`pin`, the row's column).
    /// A field added later and not here fails this, so it's added to the
    /// fixture and checked below.
    @Test func testTheFixtureHasEveryField() throws {
        let sessions = try Self.objects(Self.everything)
        let infoKeys = Set(sessions.flatMap { ($0["info"] as? [String: Any] ?? [:]).keys })
        let topKeys = Set(sessions.flatMap(\.keys))
        let info = SessionInfo(id: "x", agent: .claude, cwd: "/", title: "x", created: 0)
        let infoFields = Set(Mirror(reflecting: info).children.compactMap(\.label)).subtracting(["pin"])
        let stored = StoredSession(info: info, entries: [], resumeID: nil, shape: nil)
        let storedFields = Set(Mirror(reflecting: stored).children.compactMap(\.label))
        #expect(infoFields.subtracting(infoKeys).isEmpty, "SessionInfo fields not in the fixture: \(infoFields.subtracting(infoKeys).sorted())")
        #expect(storedFields.subtracting(topKeys).isEmpty, "StoredSession fields not in the fixture: \(storedFields.subtracting(topKeys).sorted())")
    }

    // MARK: Imported

    /// Imported into a store of its own, nothing acted on: each row as the
    /// file had it, every key and value, and read back as the same text;
    /// imported again, the same rows.
    @Test func testEveryFieldIsImportedAndReadBack() throws {
        let server = launch()
        try Data(Self.everything.utf8).write(to: file("sessions.json"))
        let path = root.appendingPathComponent("apart.sqlite").path
        let store = try SessionStore(path: path)
        #expect(server.importLegacyStore(into: store))
        let rows = try store.rows()
        let originals = try Self.objects(Self.everything)
        #expect(rows.map(\.id) == ["archived", "compacted", "openrouter", "container", "moved", "elsewhere"])
        #expect(rows.map(\.position) == Array(0..<6))
        #expect(rows.map(\.title) == ["Archived", "Compacted", "OpenRouter", "Container", "Moved", "Elsewhere"])
        #expect(rows.map(\.archived) == [true, false, false, false, false, false])
        #expect(rows.map(\.updated) == [nil, 1764000500.5, nil, nil, nil, nil])

        for (row, original) in zip(rows, originals) {
            let stored = try JSONSerialization.jsonObject(with: Data(row.stored.utf8))
            // The turn is never kept (SessionInfo.turn); OpenRouter's agent
            // reads, and is kept, as unavailable.
            var expected = original
            if row.id == "openrouter", var info = expected["info"] as? [String: Any] {
                info["agent"] = "unavailable"
                expected["info"] = info
            }
            let differ = differences(stored, expected, skipping: ["turn"])
            #expect(differ.isEmpty, "\(row.id): \(differ)")
            // And as a later save writes it: the same text again.
            let session = try JSONDecoder().decode(StoredSession.self, from: Data(row.stored.utf8))
            #expect(try SessionStore.Row.encoded(session) == row.stored, "\(row.id) read back as written")
        }

        // The recent fields, typed.
        let sessions = try rows.map { try JSONDecoder().decode(StoredSession.self, from: Data($0.stored.utf8)) }
        let compacted = sessions[1].info
        #expect(compacted.contextCompacted == 151234)
        #expect(compacted.contextUsed == nil)
        #expect(compacted.contextLimit == 200000)
        #expect(compacted.turn == nil, "never kept")
        #expect(sessions[1].queuedOrigins == [.user, .mail])
        #expect(sessions[1].queuedImages == [[], ["/tmp/fixture/queued.png"]])
        #expect(sessions[1].mailbox?.outbox.first?.problem == "Not reached")
        #expect(sessions[2].info.agent == .unavailable)
        #expect(sessions[2].info.actsAsOwner == true)
        #expect(sessions[1].info.actsAsOwner == nil)
        #expect(!sessions[2].info.agent.startable)
        #expect(sessions[3].info.inContainer == true)
        #expect(sessions[3].info.placement == .container)
        #expect(sessions[3].heldByContainer == true)
        #expect(sessions[3].toldOfDisk == "visor-sessions")
        #expect(sessions[3].wakeUps?.first?.id == "w-0a1b2c" && sessions[3].wakeUps?.first?.remaining == 3, "its wake-ups")
        #expect(sessions[4].driven == true)
        #expect(sessions[4].moreBefore == true && sessions[4].follows == "row-0", "where its rows begin")
        #expect(sessions[4].move?.conversation == "conv-m2")
        #expect(sessions[4].move?.sources.first?.name == "fixture")
        #expect(sessions[0].info.container?.size?.cpus == 2)
        #expect(sessions[0].info.continuedAs == "compacted")
        #expect(sessions[5].host == HostPathAgent(socket: "/tmp/fixture/elsewhere.sock", line: 7, carried: ["turn": "t9"], ownToken: true, jwt: true))
        #expect(sessions[5].fork == PendingFork(from: "compacted", at: "r1"))
        #expect(sessions[5].info.pendingApproval?.tool == "Bash")

        // Idempotent: the same file again is no import at all, and a file
        // with the same sessions written another way (as 0.73 writes back
        // what it read) is merged three ways to the same rows.
        #expect(server.importLegacyStore(into: store))
        #expect(try store.rows() == rows)
        let rewritten = try JSONSerialization.data(withJSONObject: originals, options: [.prettyPrinted])
        try rewritten.write(to: file("sessions.json"), options: .atomic)
        #expect(server.importLegacyStore(into: store))
        let again = try store.rows()
        #expect(again.map(\.id) == rows.map(\.id))
        #expect(again.map(\.position) == rows.map(\.position))
        #expect(again.map(\.pinned) == rows.map(\.pinned))
        for (after, before) in zip(again, rows) {
            // Both ways: nothing lost, nothing added.
            let now = try JSONSerialization.jsonObject(with: Data(after.stored.utf8))
            let then = try JSONSerialization.jsonObject(with: Data(before.stored.utf8))
            let differ = differences(now, then) + differences(then, now)
            #expect(differ.isEmpty, "\(after.id) imported again: \(differ)")
        }
        #expect(logged.all.contains { $0.contains("0 added, 0 it hasn't kept as they were") })
    }

    // MARK: Launched

    /// A server of 0.74 started on 0.73's data folder: the sessions come
    /// back in the file's order, their fields as they were, the pins moved
    /// in from messages.sqlite; the next launch reads the same from the
    /// database, and imports nothing again.
    @Test func testAnUpgradedServerBringsBackEverySession() throws {
        try Data(Self.launched.utf8).write(to: file("sessions.json"))
        try cacheWithPins()
        let first = launch()
        #expect(first.storeIsReadable)
        try checkLoaded(first)
        let written = try reader().rows()
        #expect(written.filter(\.pinned).map(\.id) == ["compacted", "moved"])

        let second = launch()
        try checkLoaded(second)
        let again = try reader().rows()
        #expect(again.map(\.id) == written.map(\.id))
        #expect(again.map(\.position) == written.map(\.position))
        #expect(again.map(\.pinned) == written.map(\.pinned))
        for (after, before) in zip(again, written) {
            let now = try JSONSerialization.jsonObject(with: Data(after.stored.utf8))
            let then = try JSONSerialization.jsonObject(with: Data(before.stored.utf8))
            // But when its mail last changed: a load's reading of the
            // mailbox stamps it.
            let differ = differences(now, then, skipping: ["mailChanged"]) + differences(then, now, skipping: ["mailChanged"])
            #expect(differ.isEmpty, "\(after.id) as a second launch writes it back: \(differ)")
        }
        #expect(logged.all.filter { $0.contains("from sessions.json into") }.count == 1, "imported once")
    }

    private func checkLoaded(_ server: VisorServer) throws {
        #expect(server.sessions.map(\.info.id) == ["archived", "compacted", "openrouter", "container", "moved"])
        #expect(server.sessions.map(\.info.pinned) == [false, true, false, false, true])

        let compacted = try #require(server.session("compacted"))
        #expect(compacted.info.contextCompacted == 151234)
        #expect(compacted.info.contextUsed == nil)
        #expect(compacted.info.usage == SessionUsage(input: 9000, cached: 7000, output: 1200, cost: 1.5))
        #expect(compacted.info.reportedModel == "claude-opus-fixture")
        #expect(compacted.info.modelAsked == true && compacted.info.modelRefused == "no access to opus")
        #expect(compacted.info.wrapperVersion == "0.15.0", "the wrapper's version, carried over")
        #expect(compacted.info.queued == ["First queued", "Second queued"])
        #expect(compacted.queuedImages == [[], ["/tmp/fixture/queued.png"]])
        #expect(compacted.queuedOrigins == [.user, .mail])
        // What a load sets itself, as from sessions.json: nothing on its
        // way to an agent this launch hasn't handed it (`delivered`), the
        // MCP servers this computer passes on (`mcp`; none here).
        #expect(compacted.info.delivered.isEmpty)
        #expect(compacted.info.mcp.isEmpty)
        #expect(compacted.info.goal == "Finish the fixture")
        #expect(compacted.info.loopCron == "*/30 * * * *")
        #expect(compacted.info.parent == "archived")
        #expect(compacted.info.origin == .branch)
        #expect(compacted.info.side.map(\.id) == ["q1", "q2"])
        #expect(!compacted.info.notifications)
        #expect(compacted.info.notificationsOff == ["turn", "custom"])
        #expect(compacted.info.notification == SessionNotification(id: "n1", text: "Hourly: the fixture", at: 1764000400.5))
        #expect(compacted.info.turnOrigin == .mail)
        #expect(compacted.info.continuedFrom == "archived")
        #expect(compacted.info.placement == .host)
        #expect(compacted.entries.map(\.id) == ["u1", "t1", "r1"])
        #expect(compacted.entries.first?.imageSizes == [ImageSize(width: 640, height: 480)])
        #expect(compacted.shownPrompts == ["p1", "p2"])
        #expect(compacted.notice == "Compacted earlier")
        #expect(compacted.reportedUsage == SessionUsage(input: 8000, cached: 6000, output: 1000, cost: 1.25))
        #expect(compacted.head == "p2")
        #expect(compacted.leaf == "r1-uuid")
        #expect(compacted.branchKept)
        #expect(compacted.closedSubagents == ["sa0"])
        #expect(compacted.mcpSwitched == ["visor": false])
        #expect(compacted.mailbox.inbox.map(\.id) == ["m1"])
        #expect(compacted.mailbox.outbox.map(\.id) == ["m2"])
        // As any load leaves them: idle, and what ran in the background
        // gone with the agent it ran in.
        #expect(!compacted.info.busy)
        #expect(compacted.info.background.isEmpty)
        #expect(compacted.info.subagents.map(\.running) == [false])

        let openrouter = try #require(server.session("openrouter"))
        // Kept before 0.82, with no kinds and no notification of its
        // agent's: every kind on, none told yet.
        #expect(openrouter.info.notificationsOff == [])
        #expect(openrouter.info.notification == nil)
        #expect(openrouter.info.agent == .unavailable)
        #expect(openrouter.info.model == "example/model")
        #expect(openrouter.entries.map(\.text) == ["Hi"])

        // Where an undriven session runs is this server's to say: its own
        // computer (in a container when the server is, which this test's
        // isn't), whatever the file said.
        let container = try #require(server.session("container"))
        #expect(container.info.inContainer == nil)
        #expect(container.info.placement == .host)
        #expect(container.info.contextUsed == 4200)

        let moved = try #require(server.session("moved"))
        #expect(moved.driven)
        #expect(moved.info.placement == .runner)
        #expect(moved.move?.runsOn == "runner-1")
        #expect(moved.move?.conversation == "conv-m2")
        #expect(moved.info.queued == ["For the runner"])
        #expect(moved.queuedOrigins == [.system])

        let archived = try #require(server.session("archived"))
        #expect(archived.info.archived)
        #expect(archived.info.agent == .codex)
        #expect(archived.info.continuedAs == "compacted")
        #expect(archived.info.container == nil, "its own container is gone since 0.50: it runs on the computer")
    }

    // MARK: A downgrade

    /// sessions.json stays for one release, read-only, as 0.73 wrote it: a
    /// downgrade to 0.73 reads it (and its pins, in messages.sqlite, left
    /// as they were), and writes over it as 0.73 does (an atomic write, a
    /// new file in its place); the next start of 0.74 merges that in.
    @Test func testA073DowngradeFindsSessionsJSON() throws {
        try Data(Self.launched.utf8).write(to: file("sessions.json"))
        try cacheWithPins()
        let upgraded = launch()
        let made = SessionRecord(info: SessionInfo(id: "made", agent: .claude, cwd: "/tmp", title: "Made on 0.74", created: 5), process: StillProcess())
        upgraded.sessions.append(made)
        upgraded.saveArchiveNow()

        // What 0.73 finds: the file as it wrote it, every session in it.
        let json = file("sessions.json")
        #expect(try String(contentsOf: json, encoding: .utf8) == Self.launched)
        let mode = (try FileManager.default.attributesOfItem(atPath: json.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o444, "read-only")
        let read = try JSONDecoder().decode([StoredSession].self, from: Data(contentsOf: json))
        #expect(read.map(\.info.id) == ["archived", "compacted", "openrouter", "container", "moved"])
        #expect(ServerCache.shared.pinnedSessions() == Set(Self.pins), "0.73's pins left where it reads them")

        // 0.73 renames one and writes the file again, as it saves.
        var older = try Self.objects(Self.launched)
        var info = try #require(older[1]["info"] as? [String: Any])
        info["title"] = "Compacted, on 0.73"
        older[1]["info"] = info
        try JSONSerialization.data(withJSONObject: older).write(to: json, options: .atomic)

        // Up again: 0.73's rename taken, what 0.74 made kept, pins kept.
        let again = launch()
        #expect(again.storeIsReadable)
        #expect(again.sessions.map(\.info.id) == ["archived", "compacted", "openrouter", "container", "moved", "made"])
        #expect((again.session("compacted")?.info.title) == "Compacted, on 0.73")
        #expect((again.session("compacted")?.info.pinned) == true)
        #expect((again.session("compacted")?.info.contextCompacted) == 151234)
        #expect((again.session("openrouter")?.info.agent) == .unavailable)
    }
}
}

/// An agent that does nothing: the store is what is under test.
@MainActor
private final class StillProcess: AgentProcess {
    let events: AsyncStream<AgentEvent>
    var skipPermissions = true
    var model: String?
    var effort: String?
    var approvalEnvironment: [String: String] = [:]
    var resumeID: String? { nil }
    var resumeCommand: String? { nil }
    var processID: Int32? { nil }

    init() { (events, _) = AsyncStream.makeStream() }

    func send(_ text: String) throws {}
    func start() throws {}
    func interrupt() {}
    func stop() {}
    func end(within deadline: Duration) async {}
}

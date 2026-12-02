// A picture sent to a session, end to end, on every placement: on the host
// path, under the real agent-wrapper (dial-in), and in the Sessions
// container (a stand-in that runs the wrapper here, sharing only its
// Sessions folder, as the real one shares the Sessions volume at the same
// path). fake-claude plays fixtures/attached_image.jsonl, whose reply says
// each attached file as it reads it, so each test sees:
//
// - the agent told a path it can read: in the container's case, a copy on
//   the folder it shares (`.visor/images/…`), never the data folder's;
// - the person's row showing the picture again, measured, at a path the
//   server reads (`GET /api/file` serves it).

import Foundation
import Synchronization
@testable import VisorAgent
@testable import VisorDriver
import VisorProtocol
@testable import VisorServer
import Testing

/// The Sessions container with no VM: each agent it's asked to start is
/// agent-wrapper run here, as the real engine runs it in the guest
/// (ContainerEngine.wrapperExec), dialling the test's driver.
final class LocalSessionsContainer: SessionsContainer {
    let sessions: String
    let wrapper: String
    let claude: String
    let driver: String
    let log: URL
    private let runs = Mutex<[Process]>([])

    init(sessions: String, wrapper: String, claude: String, driver: String, log: URL) {
        self.sessions = sessions
        self.wrapper = wrapper
        self.claude = claude
        self.driver = driver
        self.log = log
    }

    private let running = ContainerStatus(state: .running, enabled: true, canRun: true, since: 1)
    func status() async -> ContainerStatus { running }
    func start() async -> ContainerStatus { running }
    func stop() async -> ContainerStatus { running }
    func restart() async -> ContainerStatus { running }
    var sharedFolders: [String] { [sessions] }
    func settingsChanged(_ settings: ServerSettings) {}
    func loopbackPortIsFree(_ port: Int) -> Bool { true }

    func startAgent(_ agent: ContainerAgent) async throws -> any ContainerAgentRun {
        var job: [String: Any] = ["agent": agent.agent, "dispatcherURL": driver, "title": agent.title, "harness": agent.harness ?? "claude",
                                  "workingDirectory": agent.workingDirectory, "driverURL": driver, "skipPermissions": agent.skipPermissions,
                                  "labels": [String]()]
        if !agent.resumeSessionID.isEmpty { job["resumeSessionID"] = agent.resumeSessionID }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: job, options: [.sortedKeys]), as: UTF8.self)
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("AGENT_") }
        environment.merge(agent.environment) { _, own in own }
        environment["AGENT_ID"] = "\(agent.agent)@\(driver)"
        environment["AGENT_JOB"] = json
        environment["AGENT_DRIVER_URL"] = driver
        environment["AGENT_RUNNER"] = "visor-sessions"
        environment["AGENT_SESSIONS_DIR"] = sessions
        environment["AGENT_TOKEN_FD"] = "0"
        environment["AGENT_WRAPPER_CLAUDE"] = claude
        try FileManager.default.createDirectory(atPath: agent.workingDirectory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil) }
        let output = try FileHandle(forWritingTo: log)
        output.seekToEndOfFile()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: wrapper)
        process.arguments = agent.skipPermissions ? ["--skip-permissions"] : []
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: agent.workingDirectory)
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        let run = LocalRun()
        process.terminationHandler = { done in run.end(done.terminationStatus) }
        try process.run()
        run.started(process.processIdentifier)
        try input.fileHandleForWriting.write(contentsOf: Data(agent.token.utf8))
        try input.fileHandleForWriting.close()
        runs.withLock { $0.append(process) }
        return run
    }

    /// Every wrapper it started, ended.
    func stopAll() {
        for process in runs.withLock({ $0 }) where process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}

/// A wrapper run here, for the container runner.
private final class LocalRun: ContainerAgentRun {
    private let pid = Mutex<Int32>(0)
    private let ended = Mutex<(status: Int32?, waiters: [CheckedContinuation<Int32, Never>])>((nil, []))

    /// Its process, started.
    func started(_ id: Int32) { pid.withLock { $0 = id } }

    func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            let status = ended.withLock { held -> Int32? in
                if let status = held.status { return status }
                held.waiters.append(continuation)
                return nil
            }
            if let status { continuation.resume(returning: status) }
        }
    }

    func signal(_ number: Int32) async {
        let id = pid.withLock { $0 }
        if id > 0, ended.withLock({ $0.status == nil }) { kill(id, number) }
    }

    /// Ended with `status`.
    func end(_ status: Int32) {
        let waiters = ended.withLock { held -> [CheckedContinuation<Int32, Never>] in
            held.status = status
            defer { held.waiters = [] }
            return held.waiters
        }
        for waiter in waiters { waiter.resume(returning: status) }
    }
}

extension EndToEndTests {
    /// A PNG of 1 by 1.
    static let dot = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    /// `session` sent a picture, saved as the app's upload saves one: the
    /// path the agent was told (and read, its bytes counted) and the
    /// person's row for it.
    func sendPicture(_ session: String, turn: Int) async throws -> (told: String, row: TranscriptEntry) {
        let saved = try #require(AgentImages.save(data: Self.dot, mediaType: "image/png", name: "dot-\(turn).png"))
        client.send(.send(session: session, text: "what is this \(turn)", images: [saved]))
        let reply = try #require(await eventually(30) { client.replies(session, containing: "Looked at /").first },
                                 "the agent's reply\n\(said)")
        print("visor-e2e: \(reply.text)")
        let told = try #require(reply.text.split(separator: " (").first.map { String($0.dropFirst("Looked at ".count)) })
        #expect(reply.text == "Looked at \(told) (\(Self.dot.count) bytes).", "the agent read what it was told: \(reply.text)")
        let row = try #require(await eventually {
            server.session(session)?.entries.last { $0.role == .user && $0.text == "what is this \(turn)" && !$0.images.isEmpty }
        }, "the person's row, with its picture: \(server.session(session)?.entries.filter { $0.role == .user } ?? [])\n\(said)")
        #expect(row.images == [told], "the row's picture is the one the agent was told")
        #expect(row.imageSizes == [ImageSize(width: 1, height: 1)], "measured: \(row.imageSizes)")
        #expect(AgentImages.read(path: told) != nil, "GET /api/file serves it")
        _ = await eventually { server.session(session)?.info.busy == false ? true : nil }
        return (told, row)
    }

    @Test func aPictureReachesTheAgentAndItsRowOnEveryPlacement() async throws {
        setenv("VISOR_AGENT_WRAPPER", try Self.runfile("AGENT_WRAPPER"), 1)
        setenv("FAKE_CLAUDE_RECORDING", try Self.runfile("ATTACHED_RECORDING"), 1)
        defer {
            unsetenv("VISOR_AGENT_WRAPPER")
            setenv("FAKE_CLAUDE_RECORDING", (try? Self.runfile("RECORDING")) ?? "", 1)
        }
        try await start()
        let sessions = root.appendingPathComponent("Application Support/Visor/Sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let pictures = AgentImages.directory.path + "/"

        // 1. The host path: the data folder's picture, as it was saved.
        server.settings.nativeAgentsDialIn = false
        let hosted = UUID().uuidString.lowercased()
        client.send(.start(id: hosted, agent: .claude, cwd: "~", title: "A picture on the host", skipPermissions: true))
        let hostRecord = try #require(await eventually { server.session(hosted) }, "the host session started")
        client.send(.subscribe(session: hosted))
        let onHost = try await sendPicture(hosted, turn: 1)
        #expect(!hostRecord.driven)
        #expect(onHost.told.hasPrefix(pictures), "told the data folder's: \(onHost.told)")

        // 2. Under the wrapper, dialled in: the same.
        server.settings.nativeAgentsDialIn = true
        let wrapped = UUID().uuidString.lowercased()
        client.send(.start(id: wrapped, agent: .claude, cwd: "~", title: "A picture under the wrapper", skipPermissions: true))
        _ = try #require(await eventually { server.session(wrapped) }, "the wrapped session started")
        client.send(.subscribe(session: wrapped))
        // Its agent starts at its first message, under the wrapper.
        let dialled = try await sendPicture(wrapped, turn: 1)
        #expect(await dialledIn(wrapped) != nil, "the wrapper dialled the driver\n\(said)")
        #expect(dialled.told.hasPrefix(pictures), "told the data folder's: \(dialled.told)")

        // 3. In the Sessions container, which shares only Sessions: a copy
        // there, which its agent reads and its row shows.
        let container = LocalSessionsContainer(sessions: sessions.path, wrapper: try Self.runfile("AGENT_WRAPPER"),
                                               claude: try Self.runfile("FAKE_CLAUDE"), driver: "http://127.0.0.1:\(port)",
                                               log: root.appendingPathComponent("container-wrapper.log"))
        defer { container.stopAll() }
        server.sessionsContainer = container
        let placed = UUID().uuidString.lowercased()
        client.send(.start(id: placed, agent: .claude, cwd: "~", title: "A picture in the container", skipPermissions: true))
        let record = try #require(await eventually { server.session(placed) }, "the session started")
        client.send(.subscribe(session: placed))
        // A conversation to carry on there: a turn here first.
        client.send(.send(session: placed, text: "hello"))
        _ = try #require(await eventually(30) {
            client.replies(placed, containing: "Looked at nothing.").isEmpty || record.info.busy ? nil : true
        }, "its first turn, here\n\(said)")
        if case .failure(let refused) = await server.moveToContainer(placed) { Issue.record("the move was refused: \(refused)") }
        let inside = await eventually(30) {
            server.isInContainer(record) && record.info.agentState == .running && (record.process as? DrivenProcess)?.isAttached == true
                ? true : nil
        }
        let wrapperLog = (try? String(contentsOf: container.log, encoding: .utf8)) ?? ""
        try #require(inside == true, "its agent runs in the container\n\(said)\ncontainer's wrapper:\n\(wrapperLog)")
        let contained = try await sendPicture(placed, turn: 2)
        #expect(contained.told.hasPrefix(sessions.path + "/.visor/images/"), "told a copy on Sessions: \(contained.told)")
        #expect(FileManager.default.contents(atPath: contained.told) == Self.dot)

        for id in [hosted, wrapped, placed] {
            if let session = server.session(id) { server.stopAgent(session) }
        }
    }
}

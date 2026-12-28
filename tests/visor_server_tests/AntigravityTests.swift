// Antigravity in the Sessions container (VisorServer+ContainerAntigravity),
// with a container whose commands this computer's shell runs, a stand-in for
// Google's installer and a stand-in for `agy`: installed by the click alone
// and only once it runs, kept to its own folder, signed in by its own login,
// and its sessions waiting for that.

import Foundation
import Synchronization
import VisorAgent
import VisorProtocol
@testable import VisorServer
import Testing

/// The Sessions container, whose commands run here, in a home of its own.
private final class ShellContainer: SessionsContainer {
    let sessions: String, home: String
    let started = Mutex<[ContainerAgent]>([])
    let ran = Mutex<[[String]]>([])
    let standing = Mutex(ContainerStatus(state: .running, enabled: true, canRun: true, since: 1))

    init(root: URL) throws {
        sessions = root.appendingPathComponent("Sessions").path
        home = root.appendingPathComponent("guest-home").path
        for folder in [sessions, home] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
    }

    func status() async -> ContainerStatus { standing.withLock { $0 } }
    func start() async -> ContainerStatus { await status() }
    func stop() async -> ContainerStatus { await status() }
    func restart() async -> ContainerStatus { await status() }
    var sharedFolders: [String] { [sessions] }
    func settingsChanged(_ settings: ServerSettings) {}
    func loopbackPortIsFree(_ port: Int) -> Bool { true }

    private final class Run: ContainerAgentRun {
        func wait() async -> Int32 {
            try? await Task.sleep(for: .seconds(600))
            return 0
        }
        func signal(_ number: Int32) async {}
    }

    func startAgent(_ agent: ContainerAgent) async throws -> any ContainerAgentRun {
        started.withLock { $0.append(agent) }
        return Run()
    }

    func run(_ command: ContainerCommand) async throws -> ContainerCommandOutput {
        ran.withLock { $0.append(command.arguments) }
        guard command.arguments.first == "/bin/sh" || command.arguments.first?.hasSuffix("/bin/agy") == true else {
            return ContainerCommandOutput(status: 127, text: "", stopped: false)
        }
        let folder = URL(fileURLWithPath: home).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let input = folder.appendingPathComponent("in"), output = folder.appendingPathComponent("out"), reply = folder.appendingPathComponent("reply")
        try (command.input ?? Data()).write(to: input)
        try Data().write(to: output)
        // A reply waited for, then piped in, as the engine does it.
        let script = command.reply == nil ? #"exec "$@" < "$TEST_IN""#
            : #"{ while [ ! -e "$TEST_REPLY" ]; do sleep 0.05; done; cat "$TEST_REPLY"; } | "$@""#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh"] + command.arguments
        process.environment = command.environment.merging(["HOME": home, "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
                                                           "TEST_IN": input.path, "TEST_REPLY": reply.path]) { _, own in own }
        let writing = try FileHandle(forWritingTo: output)
        process.standardOutput = writing
        process.standardError = writing
        try process.run()
        let deadline = ContinuousClock.now + .seconds(20)
        var stopped = false
        while process.isRunning {
            let said = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
            command.heard?(said)
            if let line = command.reply?(), !FileManager.default.fileExists(atPath: reply.path) {
                try Data((line + "\n").utf8).write(to: reply, options: .atomic)
            }
            stopped = command.stopping() || ContinuousClock.now >= deadline
            if stopped || command.answered(said) {
                process.terminate()
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let said = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
        if !process.isRunning { return ContainerCommandOutput(status: process.terminationStatus, text: said, stopped: stopped) }
        return ContainerCommandOutput(status: 0, text: said, stopped: stopped)
    }
}

@MainActor private func eventually(_ value: () -> Bool) async -> Bool {
    for _ in 0..<500 {
        if value() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return value()
}

extension ServerTests {
@Suite(.serialized) @MainActor final class AntigravityTests {
    private let root: URL
    private let container: ShellContainer
    private let server: VisorServer
    private var home: String { container.sessions + "/.antigravity" }

    /// `agy` as far as Visor asks it: its version, its sign-in (a file in
    /// `~/.gemini`, as Google's), and its options over ACP once signed in.
    private static let agy = #"""
        #!/bin/sh
        case "$1 $2" in
        "--version "*) echo "agy 1.6.4";;
        "login --status") [ -f "$HOME/.gemini/token" ];;
        "login --no-browser") echo "Open https://accounts.google.com/o/oauth2/auth?stand-in=1"; echo "Code:"; read -r code
            [ "$code" = the-code ] || { echo "That code wasn't taken"; exit 1; }
            echo signed-in > "$HOME/.gemini/token"; echo "Signed in";;
        "acp "*) read -r first; echo '{"jsonrpc":"2.0","id":1,"result":{}}'; read -r second
            echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s","configOptions":[{"id":"model","category":"model","currentValue":"fast","options":[{"name":"Google","options":[{"value":"fast","name":"Fast"},{"value":"deep","name":"Deep","description":"Thinks longer"}]}]},{"id":"thought_level","category":"thought_level","currentValue":"low","options":[{"value":"low","name":"Low"},{"value":"high","name":"High"}]}]}}'
            sleep 5;;
        *) exit 64;;
        esac
        """#

    init() async throws {
        TestPlatform.install()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-antigravity-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        VisorServer.storeRoot = root
        VisorServer.secrets = MemorySecrets()
        container = try ShellContainer(root: root)
        server = VisorServer(port: ServerTestCase.freePort())
        server.drivenProcess = { _ in IdleProcess(agent: .antigravity, cwd: "/tmp", skipPermissions: true, resume: nil) }
        server.sessionsContainer = container
        try installer(leaving: Self.agy)
    }

    isolated deinit {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// The stand-in for Google's installer: puts `program` where Google's
    /// puts `agy`, and changes the shell's start file as it does.
    private func installer(leaving program: String?, ending: Int = 0) throws {
        let file = root.appendingPathComponent("install.sh")
        let program = program.map { "mkdir -p \"$HOME/.local/bin\"\ncat > \"$HOME/.local/bin/agy\" <<'AGY'\n\($0)\nAGY\nchmod 755 \"$HOME/.local/bin/agy\"\n" } ?? ""
        try Data("echo Downloading\n\(program)echo 'export PATH' >> \"$HOME/.bashrc\"\necho Done here >&2\nexit \(ending)\n".utf8).write(to: file)
        server.antigravityInstallerAddress = file.absoluteString
    }

    private func status() async -> ContainerStatus { await server.containerStatus { await $0.status() } }

    private func install() async throws {
        #expect(await server.antigravityAct(.install) == nil)
        #expect(await status().antigravity?.installing == true)
        #expect(await eventually { !server.antigravity.installing })
    }

    private func mode(_ path: String) -> Int? {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.intValue
    }

    @Test func itsThereOnlyOnceInstalled() async throws {
        let before = await status()
        #expect(before.antigravity == ContainerAntigravity() && !before.runs("antigravity"))
        #expect(container.ran.withLock { $0 }.allSatisfy { !$0.joined().contains("agy") }, "nothing of it run by itself")
        guard case .failure(let refusal) = await server.startSessionInContainer(agent: .antigravity) else { return #expect(Bool(false), "started") }
        #expect(refusal.reason == VisorServer.antigravityNotInstalled)

        try await install()
        #expect(server.antigravity.problem == nil, "\(server.antigravity.problem ?? "")")
        let after = await status()
        #expect(after.antigravity?.version == "1.6.4" && after.antigravity?.signedIn == false && after.runs("antigravity"))
        #expect(after.moves == ["claude", "codex"], "its sessions stay there")
        #expect(ContainerStatus(json: after.json)?.antigravity == after.antigravity)
        // Its owner's alone, nothing half-done left, the guest's own home untouched.
        #expect(mode(home) == 0o700 && mode(home + "/gemini") == 0o700)
        #expect(!FileManager.default.fileExists(atPath: home + "/installing"))
        #expect(!FileManager.default.fileExists(atPath: container.home + "/.bashrc") && !FileManager.default.fileExists(atPath: container.home + "/.local"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: container.home + "/.gemini") == home + "/gemini")
        #expect(try String(contentsOfFile: home + "/install.log", encoding: .utf8).contains("Downloading"))
    }

    /// An installer that fails, or leaves a program that doesn't run: not
    /// installed, why said, and what was there before left as it was.
    @Test func aFailedInstallCountsForNothing() async throws {
        for (program, ending) in [(Self.agy, 3), (nil, 0), ("#!/bin/sh\necho broken; exit 9", 0)] as [(String?, Int)] {
            try installer(leaving: program, ending: ending)
            try await install()
            let now = await status().antigravity
            #expect(now?.installed == false && now?.problem?.contains(home + "/install.log") == true, "\(now?.problem ?? "")")
            #expect(!FileManager.default.fileExists(atPath: home + "/bin/agy") && !FileManager.default.fileExists(atPath: home + "/installing"))
        }
        try installer(leaving: Self.agy)
        try await install()
        try installer(leaving: Self.agy, ending: 3)
        try await install()
        #expect(await status().antigravity?.installed == true, "the one before stays")
    }

    @Test func anotherProgramsFilesAreLeftAlone() async throws {
        try FileManager.default.createDirectory(atPath: container.home + "/.gemini", withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: URL(fileURLWithPath: container.home + "/.gemini/settings.json"))
        try await install()
        guard case .failure(let refusal) = await server.startSessionInContainer(agent: .antigravity) else { return #expect(Bool(false), "started") }
        #expect(refusal.reason.contains("files of another program"), "\(refusal.reason)")
        #expect(try String(contentsOfFile: container.home + "/.gemini/settings.json", encoding: .utf8) == "theirs")
    }

    /// Its session starts on its own harness, waits for its sign-in, and goes
    /// on once `/login` has made one; its models are then its own answer.
    @Test func itsSessionWaitsForItsSignIn() async throws {
        try await install()
        guard case .success(let id) = await server.startSessionInContainer(agent: .antigravity, title: "Neon") else { return #expect(Bool(false), "not started") }
        let record = try #require(server.session(id))
        let agent = try #require(container.started.withLock { $0 }.first)
        #expect(agent.harness == "antigravity" && agent.workingDirectory == container.sessions + "/Antigravity/" + id)
        #expect(agent.environment["AGENT_WRAPPER_AGY"] == home + "/bin/agy" && agent.environment["AGENT_IN_CONTAINER"] == "1")
        #expect(agent.environment["CLAUDE_CONFIG_DIR"] == nil && agent.mcpServers.isEmpty)

        record.info.agentState = .running
        server.deliver("Do this", to: record)
        #expect(record.info.queued == ["Do this"])
        #expect(record.notice == VisorServer.signInFirst(.sessions, for: .antigravity) && record.notice?.contains("signed in to Antigravity") == true)

        server.deliver("/login", to: record)
        #expect(record.notice == VisorServer.antigravityBeforeSignIn)
        #expect(await eventually { record.signIn?.url == "https://accounts.google.com/o/oauth2/auth?stand-in=1" })
        // Not removed under a sign-in being written.
        record.info.agentState = .stopped
        #expect(await server.antigravityAct(.forget)?.reason.contains("sign-in to Antigravity is under way") == true)
        record.info.agentState = .running
        record.signIn?.submit("the-code")
        #expect(await eventually { record.signIn == nil && server.antigravity.signedIn == true }, "\(record.notice ?? "")")
        #expect(mode(home + "/gemini/token") == 0o600)
        #expect(await eventually { container.started.withLock { $0.count } >= 2 }, "started again on it")

        await server.refreshAntigravity()
        let models = try #require(await status().antigravity)
        #expect(models.models.map(\.title) == ["Fast", "Deep"] && models.defaultModel == "fast")
        #expect(models.models.first?.efforts == ["low", "high"] && models.models.last?.efforts == [])
        #expect(models.catalog.title(for: "deep") == "Deep")

        // Never moved to this computer.
        guard case .failure(let refusal) = server.moveBack(id, resume: "c", cwd: "/tmp", why: "test") else { return #expect(Bool(false), "moved") }
        #expect(refusal.reason.contains("stays in the Sessions container"))
        // Not removed under an agent that runs it.
        #expect(await server.antigravityAct(.uninstall)?.reason.contains("Neon") == true)
        record.info.agentState = .stopped
        // Nothing of its starts, signs in or is installed while it goes.
        server.antigravity.removing = true
        #expect(await server.antigravityRefusal(in: .sessions)?.reason == VisorServer.antigravityBeingRemoved)
        #expect(await server.antigravityAct(.install)?.reason == VisorServer.antigravityBeingRemoved)
        server.deliver("/login", to: record)
        #expect(record.signIn == nil && record.notice == VisorServer.antigravityBeingRemoved)
        server.antigravity.removing = false
        #expect(await server.antigravityAct(.uninstall) == nil)
        #expect(!server.antigravity.removing)
        #expect(await status().antigravity?.installed == false)
        #expect(FileManager.default.fileExists(atPath: home + "/gemini/token"), "its sign-in kept")
        #expect(await server.antigravityAct(.forget) == nil)
        #expect(!FileManager.default.fileExists(atPath: home + "/gemini"))
    }

    @Test func itsNeverInTheAdminContainer() async {
        #expect(await server.antigravityRefusal(in: .admin) != nil)
        #expect(await server.adminContainerStatus { await $0.status() }.antigravity == nil)
    }
}
}

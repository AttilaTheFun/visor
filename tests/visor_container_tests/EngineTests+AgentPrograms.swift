// A newer Claude Code or Codex in the container without a new image: its
// folder shared, a version tried before it's there, the one chosen run by
// what starts next, and the way back.

import Foundation
import Testing
@testable import VisorContainerCore
import VisorProtocol

extension EngineTests {
    private func updating(_ rig: Rig, _ registry: StandInRegistry) -> ContainerEngine {
        rig.engine(agentPackages: {
            AgentPackageStore(root: $0, source: registry, registry: StandInRegistry.address, keys: registry.keys, free: { _ in nil })
        })
    }

    private func publish(_ registry: StandInRegistry, _ versions: String...) {
        for version in versions { registry.publish(.claude, version, [("claude", version, 0o755)]) }
    }

    /// Fetched and chosen, as the server does it.
    private func update(_ rig: Rig, _ engine: ContainerEngine, to version: String, previous: String? = nil) async throws {
        await rig.machines.last?.setSays("new claude", version + " (Claude Code)")
        try await engine.fetchProgram(.claude, version)
        rig.change { $0.agentPrograms[.claude] = AgentProgramChoice(version: version, previous: previous) }
        await engine.configurationChanged()
    }

    private func session(_ id: String) -> ContainerSession { ContainerSession(id: id, dispatcherURL: ContainerEngine.driverURL) }

    @Test func aFetchedVersionIsRunByWhatStartsNext() async throws {
        let rig = try await rig(), registry = StandInRegistry()
        defer { rig.remove() }
        publish(registry, "2.1.400")
        let engine = updating(rig, registry)
        #expect(await engine.start().state == .running)
        let machine = try #require(await rig.machines.last)
        #expect(machine.spec.shares.contains(ContainerBootSpec.Share(source: rig.layout.agents.path, destination: "/opt/visor/agents", readOnly: true)))
        _ = try await engine.startWrapper(session: session("before"))
        let before = try #require(await machine.execs.last)
        #expect(before.pathFirst == [] && before.environment["AGENT_WRAPPER_CLAUDE"] == nil)

        try await update(rig, engine, to: "2.1.400")
        // Tried where it will run, before it had its name.
        let tried = try #require(await machine.execs.last)
        #expect(tried.arguments.contains { $0.hasPrefix("/opt/visor/agents/claude/.partial-") && $0.hasSuffix("/claude") })
        #expect(tried.pathFirst == [] && tried.environment.isEmpty)
        #expect(await engine.programs()[.claude] == AgentPrograms(image: "2.1.356", fetched: ["2.1.400"], chosen: "2.1.400"))
        #expect(await engine.programs()[.codex] == AgentPrograms(image: "0.180.0", fetched: [], chosen: nil))

        _ = try await engine.startWrapper(session: session("after"))
        let after = try #require(await machine.execs.last)
        #expect(after.pathFirst == ["/opt/visor/agents/claude/2.1.400"])
        #expect(after.environment["AGENT_WRAPPER_CLAUDE"] == "/opt/visor/agents/claude/2.1.400/claude")
        #expect(after.environment["AGENT_WRAPPER_CODEX"] == nil)
        // Anything else run in it finds it on its PATH alone.
        _ = try await engine.exec(ContainerExec(id: "command", arguments: ["claude", "auth", "status"]))
        let command = try #require(await machine.execs.last)
        #expect(command.pathFirst == ["/opt/visor/agents/claude/2.1.400"] && command.environment.isEmpty)
        _ = await engine.stop()
    }

    @Test func oneThatDoesNotStartIsNotThere() async throws {
        let rig = try await rig(), registry = StandInRegistry()
        defer { rig.remove() }
        publish(registry, "2.1.400")
        let engine = updating(rig, registry)
        await #expect(throws: ContainerEngineError.notRunning) { try await engine.fetchProgram(.claude, "2.1.400") }
        #expect(await rig.machines.last == nil, "a click starts no container")
        #expect(await engine.start().state == .running)
        await #expect(throws: AgentPackageError.saysAnother("")) { try await engine.fetchProgram(.claude, "2.1.400") }
        #expect(await engine.programs()[.claude]?.fetched == [])
        // The next can be tried at once.
        try await update(rig, engine, to: "2.1.400")
        #expect(await engine.programs()[.claude]?.chosen == "2.1.400")
        _ = await engine.stop()
    }

    /// The one chosen, the one before and any an agent runs stay.
    @Test func versionsNoOneNeedsGo() async throws {
        let rig = try await rig(), registry = StandInRegistry()
        defer { rig.remove() }
        publish(registry, "2.1.400", "2.1.401", "2.1.402")
        let engine = updating(rig, registry)
        #expect(await engine.start().state == .running)
        try await update(rig, engine, to: "2.1.400")
        let running = try await engine.startWrapper(session: session("long"))
        try await update(rig, engine, to: "2.1.401", previous: "2.1.400")
        try await update(rig, engine, to: "2.1.402", previous: "2.1.401")
        #expect(await engine.programs()[.claude]?.fetched == ["2.1.402", "2.1.401", "2.1.400"], "2.1.400 is run by an agent")
        try await running.signal(15)
        _ = await running.wait()
        await engine.configurationChanged()
        #expect(await engine.programs()[.claude]?.fetched == ["2.1.402", "2.1.401"])

        // What a fetch broken off left goes at the next start.
        let left = rig.layout.agents.appendingPathComponent("claude/.partial-x", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        #expect(await engine.restart().state == .running)
        #expect(!FileManager.default.fileExists(atPath: left.path))
        #expect(await engine.programs()[.claude]?.fetched == ["2.1.402", "2.1.401"])
        _ = await engine.stop()
    }

    /// The image's where it's newer, unless a person went back on purpose.
    @Test(arguments: [("2.1.356", false, "2.1.400"), ("2.1.500", false, nil), ("2.1.500", true, "2.1.400"), (nil, false, "2.1.400")] as [(String?, Bool, String?)])
    func theNewerOfTheTwoIsUsed(image: String?, kept: Bool, used: String?) {
        let choice = AgentProgramChoice(version: "2.1.400", kept: kept)
        #expect(choice.inUse(over: image, of: ["2.1.400"]) == used)
        #expect(choice.inUse(over: image, of: []) == nil, "gone from the volume")
        #expect(AgentProgramChoice(previous: "2.1.400", kept: kept).inUse(over: image, of: ["2.1.400"]) == nil)
    }

    @Test func aContainerWithoutThemHasItsImagesAlone() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine()
        #expect(await engine.start().state == .running)
        rig.change { $0.agentPrograms[.claude] = AgentProgramChoice(version: "2.1.400") }
        #expect(await engine.programs() == [:])
        await #expect(throws: AgentPackageError.notHere) { try await engine.fetchProgram(.claude, "2.1.400") }
        _ = await engine.stop()
    }

    @Test func aChosenVersionIsFirstOnThePath() {
        var spec = ContainerProcessSpec(id: "a", arguments: ["claude"], environment: ["HOME": "/root"], log: URL(fileURLWithPath: "/tmp/a"))
        #expect(spec.environment(over: ["PATH=/usr/bin:/bin", "HOME=/"]) == ["PATH=/usr/bin:/bin", "HOME=/root"])
        spec.pathFirst = ["/opt/a", "/opt/b"]
        #expect(spec.environment(over: ["PATH=/usr/bin:/bin"]) == ["HOME=/root", "PATH=/opt/a:/opt/b:/usr/bin:/bin"])
        spec.environment["PATH"] = "/mine"
        #expect(spec.environment(over: ["PATH=/usr/bin"]) == ["HOME=/root", "PATH=/opt/a:/opt/b:/mine"])
    }

    /// The question itself, asked of a program that tells what it was given.
    @Test func aProgramIsAskedWithNothingOfOurs() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("asked-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func ask(_ script: String, limit: Int = 30) throws -> (status: Int32, said: [String]) {
            let program = folder.appendingPathComponent(UUID().uuidString)
            try Data("#!/bin/sh\n\(script)\n".utf8).write(to: program)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
            let asked = ContainerEngine.askingVersion(of: program.path, limit: limit)
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: asked[0])
            process.arguments = Array(asked.dropFirst())
            process.environment = ["PATH": "/usr/local/bin:/usr/bin:/bin", "HOME": "/ours", "TMPDIR": folder.path, "ANTHROPIC_API_KEY": "secret"]
            process.standardOutput = output
            try process.run()
            let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return (process.terminationStatus, said.split(separator: "\n").map(String.init))
        }
        let told = try ask(#"echo "$1"; echo "$HOME"; ls -A "$HOME" | wc -l | tr -d ' '; env | cut -d= -f1 | grep -v -e '^PWD$' -e '^_$' -e '^SHLVL$' -e '^OLDPWD$' | sort | xargs; cat; echo no >&2"#)
        #expect(told.status == 0 && told.said.count == 4, "\(told.said)")
        #expect(told.said.first == "--version" && told.said.last == "HOME PATH TMPDIR")
        let home = try #require(told.said.dropFirst().first)
        #expect(home != "/ours" && told.said.dropFirst(2).first == "0")
        #expect(!FileManager.default.fileExists(atPath: home), "its home goes with it")
        #if os(Linux)
        #expect(try ask("sleep 30", limit: 1).status == 124)
        #endif
        #expect(try ask("exit 3").status == 3)
    }
}

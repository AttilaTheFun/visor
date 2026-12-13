// One Visor volume (VisorLayout): Sessions and the checkouts are folders on
// it, shared at their usual guest paths, so the host's path and the guest's
// differ. The guest's is what agents are told; the host's is where the
// engine makes folders and writes files.

import Foundation
import Testing
import VisorContainerCore
import VisorProtocol

extension EngineTests {
    @Test func oneVolumeSharesEachHostFolderAtItsGuestPath() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let engine = rig.engine(sessions: "/Volumes/Sessions", sessionsOnHost: "/Volumes/Visor/Sessions")
        rig.change {
            $0.checkouts = "/Volumes/Sources"
            $0.checkoutsOnHost = "/Volumes/Visor/Sources"
        }
        let configuration = rig.configuration.withLock { $0 }
        #expect(engine.sharedFolderPairs(configuration) == [
            SharedFolder(host: "/Volumes/Visor/Sessions", guest: "/Volumes/Sessions"),
            SharedFolder(host: "/Volumes/Visor/Sources", guest: "/Volumes/Sources"),
        ])
        #expect(engine.sharedFolders(configuration) == ["/Volumes/Sessions", "/Volumes/Sources"], "what agents see")
        let status = await engine.start()
        #expect(status.state == .running, "\(status.errors)")
        let spec = try #require(await rig.machines.last).spec
        #expect(spec.shares.first == ContainerBootSpec.Share(source: "/Volumes/Visor/Sessions", destination: "/Volumes/Sessions", readOnly: false))
        #expect(spec.shares.last == ContainerBootSpec.Share(source: "/Volumes/Visor/Sources", destination: "/Volumes/Sources", readOnly: false))
        _ = await engine.stop()
    }

    @Test func oneVolumeMakesTheWrappersFolderAtTheHostsPath() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let host = rig.root.appendingPathComponent("Visor/Sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: host, withIntermediateDirectories: true)
        let engine = rig.engine(sessions: "/Volumes/Sessions", sessionsOnHost: host.path)
        let id = "0d6b1c1e-4f7a-4a43-9a51-6f1b8a3e2c11"
        let session = ContainerSession(id: id, dispatcherURL: "http://127.0.0.1:7434", title: "A task", prompt: "Start here", model: "opus",
                                       workingDirectory: "/Volumes/Sessions/Claude/" + id, labels: ["container"], token: "eyJ.agent.jwt",
                                       environment: [:])
        _ = try await engine.startWrapper(session: session)
        #expect(FileManager.default.fileExists(atPath: host.path + "/Claude/" + id), "made on the Mac, in the Visor volume's Sessions/")
        let exec = try #require(await rig.machines.last?.execs.last)
        #expect(exec.workingDirectory == "/Volumes/Sessions/Claude/" + id, "started in the guest's path")
        #expect(exec.environment["AGENT_SESSIONS_DIR"] == "/Volumes/Sessions")
        _ = await engine.stop()
    }

    @Test func sharedFoldersMapAtAComponentsEdge() {
        let folders = [SharedFolder(host: "/Volumes/Visor/Sessions/", guest: "/Volumes/Sessions"),
                       SharedFolder(host: "/Volumes/Visor/Sessions/src", guest: "/Volumes/Sessions/src")]
        #expect(folders.host(forGuest: "/Volumes/Sessions") == "/Volumes/Visor/Sessions")
        #expect(folders.host(forGuest: "/Volumes/Sessions/Claude/a") == "/Volumes/Visor/Sessions/Claude/a")
        #expect(folders.host(forGuest: "/Volumes/Sessions/src/x") == "/Volumes/Visor/Sessions/src/x", "the deepest")
        #expect(folders.host(forGuest: "/Volumes/SessionsOld/a") == nil)
        #expect(folders.host(forGuest: "/Volumes/Sessions/../Visor") == nil, "no way out")
        #expect(folders.host(forGuest: "relative/path") == nil)
        #expect(folders.guest(forHost: "/Volumes/Visor/Sessions/Claude/a") == "/Volumes/Sessions/Claude/a")
        #expect(folders.guest(forHost: "/Volumes/Visor/Data") == nil)
        #expect(SharedFolder("/Volumes/Sources").host(forGuest: "/Volumes/Sources/v") == "/Volumes/Sources/v", "the same path on both")
    }

    @Test func instructionsNameTheGuestsPaths() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let instructions = ContainerClaudeInstructions(folder: folder.path, checkouts: "/Volumes/Sources", sessions: "/Volumes/Sessions")
        instructions.write { _ in }
        let text = try String(contentsOf: instructions.file, encoding: .utf8)
        #expect(text.hasPrefix("@/Volumes/Sources/AGENTS.md"))
        #expect(text.contains("in /Volumes/Sessions,") && !text.contains(folder.path))
    }
}

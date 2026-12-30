// Boxes: made only where the settings have them, by a plain name, with the
// session's own id in front and its memory; listed; deleted with the
// session; and the disk they were made on never deleted unasked.

import Foundation
import Testing
import VisorContainerCore
import VisorProtocol

extension EngineTests {
    private static let session = "0tvf1ycpckdrpgpk1cvfr3yk"

    private func boxes(_ rig: Rig, program: Bool = true) async throws -> (ContainerEngine, FakeMachine) {
        if program {
            let file = rig.programs.appendingPathComponent(ToolsFolder.boxStart)
            try Data("#!/bin/sh\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let engine = rig.engine()
        #expect(await engine.start().state == .running)
        return (engine, try #require(await rig.machines.last))
    }

    @Test func aBoxIsMadeInItsSessionsFolderAndGroup() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.boxes = ContainerBoxes() }
        let (engine, machine) = try await boxes(rig)
        #expect(await machine.kernel["fs.inotify.max_user_instances"] == "8192")

        let made = try await engine.makeBox("apps", session: Self.session)
        #expect(made.folder == "/var/boxes/\(Self.session)-apps")
        #expect(made.process == 4711)
        let run = try #require(await machine.beside.first)
        #expect(run.program == "box-start")
        #expect(run.arguments == [ContainerEngine.name, "session-\(Self.session)", "/var/boxes", "\(Self.session)-apps", "/usr", "/etc"])
        #expect(run.rights == ["CAP_SYS_ADMIN", "CAP_SYS_CHROOT", "CAP_SYS_PTRACE", "CAP_SETUID", "CAP_SETGID", "CAP_MKNOD", "CAP_SETFCAP"])

        // The VM takes each id once.
        _ = try await engine.makeBox("more", session: Self.session)
        #expect(Set(await machine.beside.map(\.id)).count == 2)
        _ = await engine.stop()
    }

    @Test func withoutTheSettingThereAreNone() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        let (engine, machine) = try await boxes(rig)
        await #expect(throws: ContainerEngineError.self) { try await engine.makeBox("apps", session: Self.session) }
        await machine.setBoxes("+\(Self.session)-apps\n")
        #expect(await engine.boxes()?.isEmpty == true)
        #expect(await machine.beside.isEmpty)
        #expect(await machine.kernel.isEmpty)
        _ = await engine.stop()
    }

    @Test(arguments: ["", "Apps", "a b", "../x", "a/b", "a\nb", "-é", String(repeating: "a", count: 41)])
    func aNameThatIsntPlainIsRefused(name: String) async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.boxes = ContainerBoxes() }
        let (engine, machine) = try await boxes(rig)
        let before = await machine.execs.count
        await #expect(throws: ContainerEngineError.self) { try await engine.makeBox(name, session: Self.session) }
        #expect(await machine.beside.isEmpty)
        #expect(await machine.execs.count == before)
        _ = await engine.stop()
    }

    @Test func whyThereIsNoBoxIsSaid() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.boxes = ContainerBoxes() }
        let (engine, machine) = try await boxes(rig)
        await machine.setBeside(3, "box-start: /var/boxes/x has a box already\n")
        await #expect(throws: ContainerEngineError.noBox("The box “apps” runs already. End its first process to end it.")) {
            try await engine.makeBox("apps", session: Self.session)
        }
        await machine.setBeside(1, "box-start: /dev/null: No such file or directory\n")
        await #expect(throws: ContainerEngineError.noBox("The box couldn't be made: box-start: /dev/null: No such file or directory")) {
            try await engine.makeBox("apps", session: Self.session)
        }
        // Ended well and said no number: no box to speak of.
        await machine.setBeside(0, "")
        await #expect(throws: ContainerEngineError.self) { try await engine.makeBox("apps", session: Self.session) }
        _ = await engine.stop()
    }

    @Test func aVisorWithoutTheProgramSaysSo() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.boxes = ContainerBoxes() }
        let (engine, _) = try await boxes(rig, program: false)
        await #expect(throws: ContainerEngineError.noBox("This Visor has no box-start.")) { try await engine.makeBox("apps", session: Self.session) }
        _ = await engine.stop()
    }

    @Test func boxesAreListedAndGoWithTheirSession() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.boxes = ContainerBoxes() }
        let (engine, machine) = try await boxes(rig)
        let uuid = "294b906e-dd62-4138-be0e-91033787aee4"
        await machine.setBoxes("+\(Self.session)-apps 2048\n-\(Self.session)-old-one \n+\(uuid)-a-b \n-lost+found \n-notes \n")
        #expect(await engine.boxes(measured: true) == [ContainerBox(session: Self.session, name: "apps", running: true, bytes: 2_097_152),
                                         ContainerBox(session: Self.session, name: "old-one", running: false),
                                         ContainerBox(session: uuid, name: "a-b", running: true)])

        try await engine.endBoxes(of: Self.session)
        #expect(await machine.execs.last?.arguments.suffix(3) == ["/var/boxes", "no", "./\(Self.session)-apps"], "one that has ended is left alone")
        try await engine.deleteBoxes(of: Self.session)
        #expect(await machine.execs.last?.arguments.suffix(4) == ["/var/boxes", "yes", "./\(Self.session)-apps", "./\(Self.session)-old-one"])
        let count = await machine.execs.count
        try await engine.deleteBoxes(of: "another0session0without")
        #expect(await machine.execs.count == count + 1, "a look, and nothing to delete")
        _ = await engine.stop()
    }

    /// A session deleted while the container doesn't run: at its next start.
    @Test func aStoppedContainersBoxesGoAtItsNextStart() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.boxes = ContainerBoxes() }
        let (engine, _) = try await boxes(rig)
        _ = try await engine.makeBox("apps", session: Self.session)
        _ = await engine.stop()
        try await engine.deleteBoxes(of: Self.session)
        #expect(try String(contentsOf: rig.layout.rootfsRecord, encoding: .utf8).contains(Self.session), "remembered")
        rig.change { $0.boxes = nil }
        await rig.machines.setBoxes("-\(Self.session)-apps \n")
        #expect(await engine.start().state == .running)
        let machine = try #require(await rig.machines.last)
        var deleted = false
        for _ in 0..<200 where !deleted {
            deleted = await machine.execs.contains { $0.arguments.suffix(3) == ["/var/boxes", "yes", "./\(Self.session)-apps"] }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(deleted, "though boxes are off by now")
        _ = await engine.stop()
    }

    @Test func aDiskThatHadABoxIsSetAsideForAnotherSize() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.boxes = ContainerBoxes() }
        let (engine, _) = try await boxes(rig)
        _ = try await engine.makeBox("apps", session: Self.session)
        _ = await engine.stop()
        try Data("a box's files".utf8).write(to: rig.layout.rootfs)

        let size = rig.configuration.withLock { $0.diskGiB }
        rig.change { $0.diskGiB = size * 2 }
        #expect(await engine.start().state == .running)
        let kept = try #require(rig.layout.keptDisks().first { $0.gib == size }).file
        #expect(try Data(contentsOf: kept) == Data("a box's files".utf8))
        _ = await engine.stop()

        // Back again, and still one that had a box.
        rig.change { $0.diskGiB = size }
        #expect(await engine.start().state == .running)
        #expect(try Data(contentsOf: rig.layout.rootfs) == Data("a box's files".utf8))
        _ = await engine.stop()
        rig.change { $0.diskGiB = size * 2 }
        #expect(await engine.start().state == .running)
        #expect(FileManager.default.fileExists(atPath: kept.path))
        _ = await engine.stop()
    }

    @Test func aSettingABoxCantHaveIsRefused() {
        #expect(ContainerBoxes().refusal == nil)
        #expect(ContainerBoxes(shown: ["/usr", "/etc", "/opt/tool"]).refusal == nil)
        #expect(ContainerBoxes(shown: ["/usr", "+/opt/tool", "/root/.tool", "/opt/..two"]).refusal == nil, "hidden folders, and with the box's owners")
        for shown in ["usr", "/", "/opt/../root", "/opt/..", "/opt/./x", "/opt//x", "/tmp", "/var/lib/x", "/proc", "/opt/", "/root", "+/root", "+", "++/opt", "+/tmp", "/var", "/lib", "/work"] {
            #expect(ContainerBoxes(shown: [shown]).refusal != nil, "\(shown)")
        }
        #expect(ContainerBoxes(shown: ["/opt/tool", "+/opt/tool"]).refusal != nil, "twice")
    }

    /// The one folder a box can write in is never one of the container's own.
    @Test(arguments: ["/usr", "/usr/boxes", "/etc", "/bin", "/lib/x", "/opt/boxes", "/root", "/root/boxes", "/home/boxes", "/Volumes/Sessions",
                      "/tmp/boxes", "/var", "/var/lib/boxes", "/run/boxes", "/var/boxes/../../root", "+/var/boxes", "/", "boxes"])
    func aBoxNeverWritesInTheContainersOwnFolders(_ folder: String) {
        #expect(ContainerBoxes(folder: folder, shown: []).refusal != nil)
    }

    /// A setting written by hand is refused as the box is asked for too.
    @Test func noBoxIsMadeWhereItCouldWriteInTheHome() async throws {
        let rig = try await rig()
        defer { rig.remove() }
        rig.change { $0.boxes = ContainerBoxes(folder: "/root/boxes") }
        let engine = rig.engine()
        _ = await engine.start()
        await #expect(throws: ContainerEngineError.self) { try await engine.makeBox("apps", session: Self.session) }
        #expect(await rig.machines.last?.beside.isEmpty == true)
        _ = await engine.stop()
    }
}

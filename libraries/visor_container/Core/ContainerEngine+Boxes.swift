// Boxes (docs/containers.md, "Boxes"): an agent asks for one by a name alone,
// and Visor's box-start makes it, run beside the container with rights that
// nothing in the container has. Its folder is on the container's own disk and
// named by its session, and all of it counts as that session's memory.

import Foundation
import VisorProtocol

extension ContainerEngine {
    /// What box-start needs, and no more: each was taken away in turn, and
    /// without any one of them no box is made.
    static let boxRights = ["CAP_SYS_ADMIN", "CAP_SYS_CHROOT", "CAP_SYS_PTRACE", "CAP_SETUID", "CAP_SETGID", "CAP_MKNOD", "CAP_SETFCAP"]
    /// Programs that watch files, over all of a container: a box of a whole
    /// system has hundreds, and Linux allows 128 for the lot.
    static let boxWatchers = ("fs.inotify.max_user_instances", "8192")
    static let boxSeconds = 60

    /// Said by a start of a container whose agents may make boxes. One that
    /// can't be set is logged, and the container runs without.
    func allowForBoxes(_ machine: any ContainerMachine, _ configuration: ContainerEngineConfiguration) async {
        guard configuration.boxes != nil else { return }
        do {
            try await Self.within(context.checkTimeout) { try await machine.setKernel(Self.boxWatchers.0, to: Self.boxWatchers.1) }
        } catch {
            context.log("container: its limit of file watchers couldn't be raised, for boxes: \(Self.describe(error))")
        }
    }

    /// `session`'s box `name` made, its folder too if it isn't there: where
    /// its folder is, and its first process as the container numbers it.
    public func makeBox(_ name: String, session: String) async throws -> (folder: String, process: Int) {
        guard ContainerBox.isName(name) else { throw ContainerEngineError.noBox("A box's name is 1 to 40 of a-z, 0-9 and “-”.") }
        guard ContainerBox.isSession(session) else { throw ContainerEngineError.noBox("This session's id can't name a box.") }
        return try await alone { try await self.makeBoxAlone(name, session: session) }
    }

    private func makeBoxAlone(_ name: String, session: String) async throws -> (folder: String, process: Int) {
        guard state == .running, let machine, let layout else { throw ContainerEngineError.notRunning }
        guard let boxes = context.configuration().boxes else { throw ContainerEngineError.noBox("Boxes are off in this container's settings.") }
        if let refusal = boxes.refusal { throw ContainerEngineError.noBox(refusal) }
        guard let tools = layout.tools(version: context.version),
              FileManager.default.isExecutableFile(atPath: tools.appendingPathComponent(ToolsFolder.boxStart).path) else {
            throw ContainerEngineError.noBox("This Visor has no \(ToolsFolder.boxStart).")
        }
        let booting = generation
        let folder = ContainerBox.folder(session: session, name: name)
        let path = boxes.folder + "/" + folder
        // By the container's own root, as an agent would.
        guard try await shell("mkdir -p -- \"$1\"", [path], machine, layout).status == 0 else {
            throw ContainerEngineError.noBox("Its folder, \(path), couldn't be made.")
        }
        // Before there is one: a disk with a box on it is never deleted unasked.
        if var record = RootfsRecord.read(layout.rootfsRecord), record.hadBoxes != true {
            record.hadBoxes = true
            try record.write(layout.rootfsRecord)
        }
        guard generation == booting, self.machine != nil else { throw ContainerEngineError.notRunning }
        boxesMade += 1
        let id = "box-start-\(booting)-\(boxesMade)"
        let arguments = [context.name, "session-" + session, boxes.folder, folder] + boxes.shown
        let (status, said) = try await machine.runBeside(ToolsFolder.boxStart, arguments: arguments, rights: Self.boxRights, id: id)
        let words = said.split(separator: "\n").last.map(String.init) ?? ""
        guard status == 0, words.hasPrefix("box "), let process = Int(words.dropFirst("box ".count)), process > 1 else {
            context.log("container: no box \(folder): \(words.isEmpty ? "box-start ended with \(status)" : words)")
            if status == 3 { throw ContainerEngineError.noBox("The box “\(name)” runs already. End its first process to end it.") }
            throw ContainerEngineError.noBox("The box couldn't be made: \(words.isEmpty ? "box-start ended with \(status)" : words)")
        }
        context.log("container: box \(folder) made (process \(process))")
        return (path, process)
    }

    /// The boxes on its disk, `measured` with what their files take; none
    /// while it doesn't run, or never had one. Nil: it didn't say in time.
    public func boxes(measured: Bool = false) async -> [ContainerBox]? {
        guard state == .running, let layout, context.configuration().boxes != nil || RootfsRecord.read(layout.rootfsRecord)?.hadBoxes == true else { return [] }
        return try? await alone { try await self.boxesAlone(measured: measured) }
    }

    /// The boxes' folder: the setting's, or the usual one once they're off.
    private var boxesFolder: String { (context.configuration().boxes ?? ContainerBoxes()).folder }

    private func boxesAlone(measured: Bool = false) async throws -> [ContainerBox] {
        guard let machine, let layout else { return [] }
        // A box's first process holds its lock for as long as the box is there.
        let look = """
            cd "$1" 2>/dev/null || exit 0
            for box in *; do
              [ -d "$box" ] || continue
              size=; [ "$2" = no ] || size=$(du -skx "./$box" 2>/dev/null | cut -f1)
              if [ -f "$box/box.lock" ] && ! flock -n "$box/box.lock" true; then echo "+$box $size"; else echo "-$box $size"; fi
            done
            """
        let (_, said) = try await shell(look, [boxesFolder, measured ? "yes" : "no"], machine, layout)
        return said.split(separator: "\n").compactMap(Self.box(listed:))
    }

    /// `+<session>-<name> <KiB>`; nil for a folder that no session's box has.
    static func box(listed line: Substring) -> ContainerBox? {
        guard let first = line.first, first == "+" || first == "-" else { return nil }
        let said = line.dropFirst().split(separator: " ", maxSplits: 1)
        guard let folder = said.first.map(String.init) else { return nil }
        // An id of Visor's own has no "-"; another agent's is a UUID.
        let parts = folder.split(separator: "-", omittingEmptySubsequences: false)
        let uuid = parts.count > 5 && parts.prefix(5).map(\.count) == [8, 4, 4, 4, 12]
        let session = parts.prefix(uuid ? 5 : 1).joined(separator: "-")
        let name = String(folder.dropFirst(session.count + 1))
        guard ContainerBox.isSession(session), ContainerBox.isName(name) else { return nil }
        return ContainerBox(session: session, name: name, running: first == "+", bytes: said.count == 2 ? Double(said[1]).map { $0 * 1024 } : nil)
    }

    /// `session`'s boxes ended: its folders stay, for when it comes back.
    public func endBoxes(of session: String) async throws { try await leaveBoxes(of: session, delete: false) }

    /// `session`'s boxes ended, and their folders deleted: a session deleted.
    /// While it doesn't run, at its next start.
    public func deleteBoxes(of session: String) async throws {
        guard ContainerBox.isSession(session) else { return }
        if state == .running { return try await leaveBoxes(of: session, delete: true) }
        let layout = try layout ?? context.locate()
        guard var record = RootfsRecord.read(layout.rootfsRecord), record.hadBoxes == true else { return }
        record.boxesToDelete = Array(Set((record.boxesToDelete ?? []) + [session])).sorted()
        try record.write(layout.rootfsRecord)
    }

    /// The boxes of sessions deleted while it didn't run, once it does:
    /// beside its start, which doesn't wait for it.
    func deleteOwedBoxes(_ layout: ContainerLayout) {
        guard let owed = RootfsRecord.read(layout.rootfsRecord)?.boxesToDelete, !owed.isEmpty else { return }
        Task {
            for session in owed {
                do {
                    try await self.leaveBoxes(of: session, delete: true)
                    guard var record = RootfsRecord.read(layout.rootfsRecord) else { return }
                    record.boxesToDelete?.removeAll { $0 == session }
                    try record.write(layout.rootfsRecord)
                } catch {
                    self.context.log("container: session \(session)'s boxes weren't deleted: \(Self.describe(error))")
                }
            }
        }
    }

    private func leaveBoxes(of session: String, delete: Bool) async throws {
        guard ContainerBox.isSession(session) else { return }
        try await alone {
            guard let machine = await self.machine, let layout = await self.layout else { return }
            let folder = await self.boxesFolder
            let mine = try await self.boxesAlone().filter { $0.session == session && (delete || $0.running) }
            guard !mine.isEmpty else { return }
            // A box is whole in its first process: with that, all of it ends.
            // It's the one named "box" that has the lock's file open.
            let end = """
                cd "$1" || exit 1
                delete="$2"
                shift 2
                for box in "$@"; do
                  if [ -f "$box/box.lock" ] && ! flock -n "$box/box.lock" true; then
                    lock=$(stat -c %d:%i "$box/box.lock")
                    for process in /proc/[0-9]*; do
                      [ "$(cat "$process/comm" 2>/dev/null)" = box ] || continue
                      stat -L -c %d:%i "$process"/fd/* 2>/dev/null | grep -qx "$lock" && kill -9 "${process#/proc/}"
                    done
                    flock -w 20 "$box/box.lock" true || { echo "$box runs on"; exit 1; }
                  fi
                  [ "$delete" = no ] || rm -rf --one-file-system -- "$box"
                done
                """
            let (status, said) = try await self.shell(end, [folder, delete ? "yes" : "no"] + mine.map { "./" + $0.folder }, machine, layout)
            self.context.log("container: \(mine.count) box\(mine.count == 1 ? "" : "es") of session \(session) \(delete ? "deleted" : "ended")"
                             + (status == 0 ? "" : ", not wholly: \(said.suffix(200))"))
            if status != 0 { throw ContainerEngineError.noBox("not all of session \(session)'s boxes could be \(delete ? "deleted" : "ended").") }
        }
    }

    /// A few lines run in the container, and what they said.
    private func shell(_ script: String, _ arguments: [String], _ machine: any ContainerMachine, _ layout: ContainerLayout) async throws -> (status: Int32, said: String) {
        boxesMade += 1
        let log = layout.log(process: "boxes")
        try? FileManager.default.removeItem(at: log)
        let spec = ContainerProcessSpec(id: "boxes-\(generation)-\(boxesMade)", arguments: ["/bin/sh", "-c", script, "sh"] + arguments, log: log)
        guard let status = try await Self.run(machine.exec(spec), within: .seconds(Self.boxSeconds)) else {
            throw ContainerEngineError.noBox("The container didn't answer within \(Self.boxSeconds) seconds.")
        }
        return (status, String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self))
    }

    /// One after another: a look takes each box's lock for a moment, and a
    /// box being made meanwhile would find it taken.
    private func alone<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let before = boxing
        let task = Task { () async throws -> T in
            await before?.value
            // A VM that doesn't answer holds up no other look for good.
            return try await Self.within(.seconds(2 * Self.boxSeconds), work)
        }
        boxing = Task { _ = await task.result }
        return try await task.value
    }
}

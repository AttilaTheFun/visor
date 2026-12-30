// Boxes with a real container (--box; docs/containers.md, "Boxes"): the
// shipping engine and its helper, box-start, run beside a throwaway container
// with the rights the engine gives it, and nothing of it asked for otherwise.
//
// 1. Off is off: no box, no helper, no more rights, the usual limit of file
//    watchers.
// 2. On: a box as its session's agent finds it, its mounts printed.
// 3. The helper's rights stay with it: not an agent's, nor a box's, nor to be
//    had by a setuid program or one marked with them.
// 4. The box's tree is built where the container can't reach it: boxes made
//    while the container's root does what it can to disturb that, each
//    compared, mount by mount, with one made in peace. The disturbing is a
//    folder's of its own (--disturb), and so is a control: a helper that
//    builds the tree elsewhere, for which the comparing has to say so.
// 5. The folders the settings take, and those they refuse.
// 6. Four boxes at once, one ended while it works, and the helper's processes
//    ended in the middle of their work: nothing left over.
// 7. The container's end with boxes at work: in its usual time, its disk clean.
// 8. What it costs: a start with and without, and a box.
//
// What is outside the container, in its VM, isn't seen from here: that the
// helper is gone is known by its exit, which the engine waits for.

import Foundation
import VisorContainer
import VisorContainerCore
import VisorProtocol

extension DiskTrial {
    private static let layoutName = "box"
    /// Two sessions: a word of Visor's own kind, and a UUID.
    private static let session = "trial00000000000000000one"
    private static let other = "00000000-1111-4222-8333-444444444444"
    private static let boxesFolder = ContainerBoxes.defaultFolder

    func runBoxChecks(_ rig: TrialRig, _ checks: inout Checks) async throws {
        let program = options.linux.appendingPathComponent(ToolsFolder.boxStart)
        Self.say("the helper: \(program.path), SHA-256 \((try? ReadOnlyDiskFile().read(path: program.path).sha256) ?? "can't be read")")

        // A disk of an earlier run that didn't come to its end would have its boxes.
        for name in [Self.layoutName, "box-control"] {
            try? FileManager.default.removeItem(at: rig.containersRoot.appendingPathComponent(name, isDirectory: true))
        }
        Self.say("---- 1. off")
        rig.boxes = nil
        var rights = ""
        let stopOff = try await withBoxes(rig) { engine in
            rights = await checkOff(engine, rig, &checks)
        }

        rig.boxes = ContainerBoxes()
        try await withBoxes(rig) { engine in
            for session in [Self.session, Self.other] { _ = await Self.exec(engine, "group", Self.sh(BoxScripts.group, session)) }
            Self.say("---- 2. on")
            let peace = await checkOn(engine, rights: rights, &checks)
            if let peace {
                Self.say("---- 4. disturbed")
                try await checkDisturbed(engine, peace, &checks)
            }
            Self.say("---- 5. folders")
            await checkFolders(engine, rig, &checks)
            if let peace {
                Self.say("---- 6. several, and ended in the middle")
                await checkSeveral(engine, peace, &checks)
            }
        }
        if options.disturb != nil {
            Self.say("---- 4. disturbed, with the control")
            try await checkControl(rig, &checks)
        }
        Self.say("---- 7. the end")
        try await checkEnd(rig, stopOff: stopOff, &checks)
        Self.say("---- 8. cost")
        try await checkBoxCost(rig, &checks)
    }

    // MARK: 1. Off

    /// The rights an agent's process has, for comparing.
    private func checkOff(_ engine: ContainerEngine, _ rig: TrialRig, _ checks: inout Checks) async -> String {
        do {
            _ = try await engine.makeBox("off", session: Self.session)
            checks.record("off: no box is made", false)
        } catch {
            checks.record("off: no box is made (\(error))", "\(error)".contains("Boxes are off"))
        }
        await record("off", await Self.exec(engine, "off", Self.sh(BoxScripts.off, ContainerEngine.name)), &checks)
        let listed = await engine.boxes()
        checks.record("off: the engine lists none", listed?.isEmpty == true)
        let limit = await Self.watcherLimit(engine)
        checks.record("off: the limit of file watchers is Linux's own (\(limit))", limit == "128")
        let watchers = await Self.exec(engine, "watchers", Self.sh(BoxScripts.watchers))
        checks.record("off: and holds (\(watchers.output) made of 400)", Int(watchers.output).map { (1...128).contains($0) } ?? false)
        await checkRights(engine, "off", &checks)
        return await Self.exec(engine, "rights", Self.sh(BoxScripts.rights)).output
    }

    private func checkRights(_ engine: ContainerEngine, _ when: String, _ checks: inout Checks) async {
        let who = await Self.exec(engine, "who", Self.sh(BoxScripts.whoHasMore))
        let lines = who.output.split(separator: "\n")
        let looked = lines.last.flatMap { $0.hasPrefix("looked at ") ? Int($0.dropFirst("looked at ".count)) : nil } ?? 0
        checks.record("\(when): no process of the container has one of the helper's rights, in any set (\(lines.joined(separator: "; ")))",
                      lines.count == 1 && looked >= 3)
    }

    private static func watcherLimit(_ engine: ContainerEngine) async -> String {
        await exec(engine, "limit", ["cat", "/proc/sys/fs/inotify/max_user_instances"]).output
    }

    // MARK: 2 and 3. On

    /// What a box made in peace looks like; nil when none could be made.
    private func checkOn(_ engine: ContainerEngine, rights: String, _ checks: inout Checks) async -> String? {
        let limit = await Self.watcherLimit(engine)
        checks.record("on: the limit of file watchers is 8192 (\(limit))", limit == "8192")
        let watchers = await Self.exec(engine, "watchers", Self.sh(BoxScripts.watchers))
        checks.record("on: more can be made (\(watchers.output) of 400)", watchers.output == "400")
        let now = await Self.exec(engine, "rights", Self.sh(BoxScripts.rights)).output
        checks.record("on: an agent's process has the rights it had with boxes off (\(now))", !now.isEmpty && now == rights)
        let mountsBefore = await Self.exec(engine, "own-mounts", Self.sh(BoxScripts.ownMounts)).output

        let made: (folder: String, process: Int)
        do {
            made = try await engine.makeBox("trial", session: Self.session)
        } catch {
            checks.record("on: a box is made (\(error))", false)
            return nil
        }
        checks.record("on: a box is made (\(made.folder), process \(made.process))", made.folder == "\(Self.boxesFolder)/\(Self.session)-trial")
        guard let peace = await Self.look(engine, made.process) else {
            checks.record("on: the box can be looked at", false)
            return nil
        }
        for line in peace.split(separator: "\n") { Self.say("  box: \(line)") }
        checkMounts(peace, folder: made.folder, &checks)
        await record("box", await Self.exec(engine, "box", Self.sh(BoxScripts.box, "\(made.process)", made.folder, Self.session, ContainerEngine.name)), &checks)
        do {
            _ = try await engine.makeBox("trial", session: Self.session)
            checks.record("on: a second box for its folder is refused", false)
        } catch {
            checks.record("on: a second box for its folder is refused (\(error))", "\(error)".contains("runs already"))
        }

        Self.say("---- 3. rights")
        await record("rights", await Self.exec(engine, "more", Self.sh(BoxScripts.noMoreRights, "\(made.process)")), &checks)
        await checkRights(engine, "with a box", &checks)
        let left = await Self.exec(engine, "helpers", Self.sh("cat /proc/[0-9]*/comm | grep -c '^box-start$'"))
        checks.record("the helper has no process in the container once the box stands (\(left.output))", left.output == "0")

        do { try await engine.endBoxes(of: Self.session) } catch { checks.fail("the box is ended", "\(error)") }
        await checkNothingLeft(engine, "after the box", mountsBefore: mountsBefore, &checks)
        // Made again in its folder, it's the same box.
        do {
            let again = try await engine.makeBox("trial", session: Self.session)
            let looks = await Self.look(engine, again.process, end: true)
            checks.record("a box made again is the same, mount by mount", looks == peace)
        } catch {
            checks.fail("a box is made again", "\(error)")
        }
        return peace
    }

    /// Only the box's own can be written, and nothing of the engine's is there.
    private func checkMounts(_ look: String, folder: String, _ checks: inout Checks) {
        let mounts = look.split(separator: "\n").filter { !$0.hasPrefix("names: ") }.map { $0.split(separator: " ").map(String.init) }.filter { $0.count == 4 }
        let writable = Set(mounts.filter { !$0[2].split(separator: ",").contains("ro") }.map { $0[0] })
        let own: Set = [folder, "/tmp", "/var/tmp", "/var/lib", "/work", "/run", "/dev/pts", "/dev/shm", "/proc", "/run/box/second/proc"]
        checks.record("box: what can be written is its own alone (\(writable.sorted().joined(separator: " ")))", !writable.isEmpty && writable.isSubset(of: own))
        let at = Dictionary(mounts.map { ($0[0], $0) }, uniquingKeysWith: { _, last in last })
        for (place, root) in [("/usr", "/usr"), ("/etc", "/etc"), (folder, folder), ("/tmp", folder + "/tmp"), ("/work", folder + "/work")] {
            checks.record("box: \(place) is the container's \(root)", at[place]?[1] == root)
        }
        for place in ["/proc/sys", "/run/box/second/proc/sys"] {
            checks.record("box: \(place) is read-only", at[place]?[2].split(separator: ",").contains("ro") == true)
        }
        checks.record("box: no mount is a share of the Mac's", !mounts.isEmpty && !mounts.contains { $0[3] == "virtiofs" })
        checks.record("box: each mount but /proc's is nosuid", mounts.allSatisfy { $0[2].contains("nosuid") })
    }

    private func checkNothingLeft(_ engine: ContainerEngine, _ when: String, mountsBefore: String, _ checks: inout Checks) async {
        let left = await Self.exec(engine, "left", Self.sh(BoxScripts.leftOver, "50"))
        checks.record("\(when): no process of a box's is left (\(left.output.isEmpty ? "none" : left.output))", left.ran && left.status == 0 && left.output.isEmpty)
        let mounts = await Self.exec(engine, "own-mounts", Self.sh(BoxScripts.ownMounts)).output
        let differences = Self.differences(mountsBefore, mounts)
        checks.record("\(when): nothing is left mounted in the container (\(differences.isEmpty ? "no difference" : differences))", !mounts.isEmpty && differences.isEmpty)
    }

    // MARK: 4. Disturbed

    /// What --disturb's folder has (its files are the person's own):
    /// `cases`, a name on each line; `prepare`, run once; `disturb <case>`,
    /// which goes on until it's ended; `restore`, which ends it and puts all
    /// back as it was; and `control`, a helper whose boxes they do change.
    private static let disturbing = "/root/disturb"

    /// The cases, once the container has the files; empty without a folder.
    private func bringDisturbing(_ engine: ContainerEngine, _ checks: inout Checks) async throws -> [String] {
        guard let folder = options.disturb else {
            Self.say("NOT RUN: boxes made while they're disturbed: no --disturb")
            return []
        }
        let files = FileManager.default
        let shared = options.work.resolvingSymlinksInPath().appendingPathComponent("sessions/disturb", isDirectory: true)
        try? files.removeItem(at: shared)
        try files.createDirectory(at: shared, withIntermediateDirectories: true)
        for name in try files.contentsOfDirectory(atPath: folder.path) where name != "control" {
            try files.copyItem(at: folder.appendingPathComponent(name), to: shared.appendingPathComponent(name))
        }
        let script = "rm -rf \(Self.disturbing) && cp -r \(TrialRig.sessionsInGuest)/disturb \(Self.disturbing) && cd \(Self.disturbing) && chmod 755 prepare disturb restore && ./prepare"
        let ready = await Self.exec(engine, "prepare", Self.sh(script))
        let cases = try String(contentsOf: folder.appendingPathComponent("cases"), encoding: .utf8).split(separator: "\n").map(String.init)
        checks.record("the disturbing is ready: \(cases.joined(separator: ", "))", ready.status == 0 && !cases.isEmpty)
        if ready.status != 0 { Self.say("it said: \(ready.output)") }
        return ready.status == 0 ? cases : []
    }

    private struct Tally {
        var made = 0, refused = 0
        var different: [String] = []
        /// Boxes of which nothing can be said: they couldn't be looked at, or what was said isn't one look's.
        var unclear: [String] = []
        /// Boxes that were made and had ended when they were looked at, which only one whose processes are ended may.
        var ended: [String] = []
        var whys: [String: Int] = [:]
        var seconds = 0.0
        var said: String { "in \(DiskTrial.seconds(seconds)): \(made) made, \(refused) refused, \(different.count) not as in peace, \(ended.count) ended before they were looked at, \(unclear.count) unclear" }
    }

    /// Boxes made one after another for `seconds`, each compared and ended.
    private func makeMany(_ engine: ContainerEngine, _ peace: String, seconds: Double, untilDifferent: Bool = false) async -> Tally {
        var tally = Tally()
        let began = Date()
        let until = began.addingTimeInterval(seconds)
        while Date() < until, !(untilDifferent && !tally.different.isEmpty) {
            do {
                let made = try await engine.makeBox("trial", session: Self.session)
                tally.made += 1
                let said = await Self.exec(engine, "look", Self.sh(BoxScripts.look, "\(made.process)", "end"))
                let mounts = Self.mounts(said.output)
                if let why = Self.unclear(said) {
                    tally.unclear.append("process \(made.process), \(why): \(said.output)")
                } else if said.output.contains("there: no"), mounts.isEmpty || mounts == Self.mounts(peace) {
                    // One that has ended has none of its mounts: with a part of them it would be a box that wasn't whole.
                    tally.ended.append("process \(made.process), \(mounts.count) mounts to be seen")
                } else if said.output != peace {
                    tally.different.append("process \(made.process): " + Self.differences(peace, said.output))
                }
            } catch {
                tally.refused += 1
                tally.whys[String("\(error)".filter { !$0.isNumber }.prefix(160)), default: 0] += 1
            }
        }
        tally.seconds = Date().timeIntervalSince(began)
        return tally
    }

    private func disturb(_ engine: ContainerEngine, _ one: String, _ peace: String, untilDifferent: Bool = false, _ checks: inout Checks) async throws -> Tally {
        let disturbing = try await engine.exec(ContainerExec(id: "disturb-\(UUID().uuidString)", arguments: Self.sh("cd \(Self.disturbing) && exec ./disturb \"$1\"", one)))
        try? await Task.sleep(for: .milliseconds(500))
        let running = await Self.exec(engine, "disturbing", Self.sh("pgrep -f '[.]/disturb' >/dev/null"))
        let tally = await makeMany(engine, peace, seconds: Double(options.disturbSeconds), untilDifferent: untilDifferent)
        let still = await Self.exec(engine, "disturbing", Self.sh("pgrep -f '[.]/disturb' >/dev/null"))
        checks.record("\(one): it was disturbed from the first box to the last", running.status == 0 && still.status == 0)
        let restored = await Self.exec(engine, "restore", Self.sh("cd \(Self.disturbing) && ./restore"))
        checks.record("\(one): put back", restored.status == 0)
        if !restored.output.isEmpty { Self.say("  restore: \(restored.output)") }
        _ = await disturbing.wait()
        Self.say("\(one): \(tally.said)")
        for (why, count) in tally.whys.sorted(by: { $0.key < $1.key }) { Self.say("  refused \(count) times: \(why)") }
        for different in tally.different.prefix(2) { Self.say("  not as in peace: \(different.prefix(1500))") }
        for unclear in tally.unclear.prefix(2) { Self.say("  unclear: \(unclear.prefix(1500))") }
        for ended in tally.ended.prefix(5) { Self.say("  ended before it was looked at: \(ended)") }
        return tally
    }

    private func checkDisturbed(_ engine: ContainerEngine, _ peace: String, _ checks: inout Checks) async throws {
        let mountsBefore = await Self.exec(engine, "own-mounts", Self.sh(BoxScripts.ownMounts)).output
        for one in try await bringDisturbing(engine, &checks) {
            let tally = try await disturb(engine, one, peace, &checks)
            checks.record("\(one): every box is as in peace (\(tally.said))", tally.different.isEmpty)
            checks.record("\(one): each was looked at, once, while it was there", tally.unclear.isEmpty && tally.ended.isEmpty)
            checks.record("\(one): enough were made to say so (\(tally.made))", tally.made >= 20)
            await checkNothingLeft(engine, one, mountsBefore: mountsBefore, &checks)
        }
    }

    /// The same with the control: the comparing has to find a difference.
    private func checkControl(_ rig: TrialRig, _ checks: inout Checks) async throws {
        guard let folder = options.disturb else { return }
        let files = FileManager.default
        let linux = options.work.resolvingSymlinksInPath().appendingPathComponent("linux-control", isDirectory: true)
        try? files.removeItem(at: linux)
        try files.copyItem(at: options.linux.resolvingSymlinksInPath(), to: linux)
        defer { try? files.removeItem(at: linux) }
        let program = linux.appendingPathComponent(ToolsFolder.boxStart)
        try files.removeItem(at: program)
        try files.copyItem(at: folder.appendingPathComponent("control"), to: program)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        Self.say("the control: SHA-256 \((try? ReadOnlyDiskFile().read(path: program.path).sha256) ?? "can't be read")")
        try await withBoxes(rig, name: "box-control", linux: linux) { engine in
            _ = await Self.exec(engine, "group", Self.sh(BoxScripts.group, Self.session))
            let made = try await engine.makeBox("trial", session: Self.session)
            guard let peace = await Self.look(engine, made.process, end: true) else {
                checks.record("the control: its box can be looked at", false)
                return
            }
            var found: String?
            for one in try await bringDisturbing(engine, &checks) where found == nil {
                let tally = try await disturb(engine, one, peace, untilDifferent: true, &checks)
                if !tally.different.isEmpty { found = "\(one): \(tally.said)" }
            }
            checks.record("the control: a difference is found, so one would have been above (\(found ?? "it wasn't"))", found != nil)
        }
    }

    // MARK: 5. Folders

    private func checkFolders(_ engine: ContainerEngine, _ rig: TrialRig, _ checks: inout Checks) async {
        checks.record("as it's turned on, a box sees /usr and /etc and has its folder in /var/boxes",
                      ContainerBoxes().shown == ["/usr", "/etc"] && ContainerBoxes().folder == "/var/boxes")
        // Each is asked of the engine too, whose own check it is; no helper runs then.
        var refused: [(String, ContainerBoxes)] = ["/usr/boxes", "/etc", "/bin/x", "/sbin", "/lib/x", "/boot", "/opt/visor", "/root", "/root/boxes", "/home/x",
                                                   "/Volumes/Sessions", "/Volumes/Sources", "/tmp", "/var", "/run/x", "/proc", "/dev/shm", "/", "/var/../etc", "boxes"].map {
            ("its folder in \($0)", ContainerBoxes(folder: $0))
        }
        refused += ["/root", "+/root", "/proc", "/sys", "/run", "/run/agent-proxy", "/dev", "/", "/usr/../root", "/tmp", "/var"].map { ("\($0) shown", ContainerBoxes(shown: ["/usr", $0])) }
        for (what, boxes) in refused {
            rig.boxes = boxes
            var said = "a box was made"
            do {
                _ = try await engine.makeBox("folders", session: Self.session)
            } catch {
                said = "\(error)"
            }
            checks.record("refused: \(what) (\(said))", boxes.refusal.map(said.contains) ?? false)
        }
        rig.boxes = ContainerBoxes()
        let logs = rig.logLines().contains { $0.contains("-folders made") }
        let none = await Self.exec(engine, "folders", ["test", "!", "-e", "\(Self.boxesFolder)/\(Self.session)-folders"])
        checks.record("refused: nothing was made for them", !logs && none.ran && none.status == 0)
    }

    // MARK: 6. Several

    /// Four boxes made at once, two of each session, a program at work in each.
    private func makeFour(_ engine: ContainerEngine, _ checks: inout Checks) async -> [(folder: String, process: Int)] {
        let made = await withTaskGroup(of: (folder: String, process: Int)?.self) { group in
            for session in [Self.session, Self.other] {
                for name in ["one", "two"] { group.addTask { try? await engine.makeBox(name, session: session) } }
            }
            var all: [(folder: String, process: Int)] = []
            for await one in group { if let one { all.append(one) } }
            return all
        }
        checks.record("four boxes asked for at once are made", Set(made.map(\.process)).count == 4)
        var busy = 0
        for box in made {
            let program = await Self.exec(engine, "busy", Self.sh(BoxScripts.busy, "\(box.process)"))
            if program.ran, program.status == 0 { busy += 1 } else { Self.say("no program in \(box.folder): \(program.output)") }
        }
        checks.record("and a program is at work in each", busy == 4)
        return made
    }

    private func checkSeveral(_ engine: ContainerEngine, _ peace: String, _ checks: inout Checks) async {
        let mountsBefore = await Self.exec(engine, "own-mounts", Self.sh(BoxScripts.ownMounts)).output
        let made = await makeFour(engine, &checks)
        guard let first = made.first(where: { $0.folder.hasSuffix("\(Self.session)-one") }) else { return }
        let running = await engine.boxes()?.filter(\.running).map(\.folder).sorted() ?? []
        checks.record("the engine lists the four as running (\(running.count))", running.count == 4)

        let counts = await Self.exec(engine, "kill", Self.sh(BoxScripts.kill, "\(first.process)")).output.split(separator: " ").compactMap { Int($0) }
        checks.record("one is ended while it works: its processes go, the others' stay (\(counts.map(String.init).joined(separator: " to ")))",
                      counts.count == 2 && counts[1] < counts[0] && counts[1] > 0)
        let after = await engine.boxes()?.filter(\.running).map(\.folder).sorted() ?? []
        checks.record("the engine lists the other three", after.count == 3 && !after.contains("\(Self.session)-one"))
        let kept = await Self.exec(engine, "kept", ["cat", first.folder + "/work/kept"])
        checks.record("its files stay", kept.output == "kept")
        do {
            try await engine.endBoxes(of: Self.session)
            let left = await engine.boxes()?.filter(\.running).map(\.session) ?? []
            checks.record("a session's boxes are ended, another's not", left == [Self.other, Self.other])
            try await engine.deleteBoxes(of: Self.other)
            let folders = await engine.boxes()?.map(\.session) ?? [Self.other]
            checks.record("a deleted session's go with their folders", !folders.contains(Self.other))
        } catch {
            checks.fail("a session's boxes are ended", "\(error)")
        }
        await checkNothingLeft(engine, "after the four", mountsBefore: mountsBefore, &checks)

        // The helper's own processes in the container, ended as they come.
        async let killer = Self.exec(engine, "kill-makers", Self.sh(BoxScripts.killMakers, "20"))
        try? await Task.sleep(for: .milliseconds(500))
        let tally = await makeMany(engine, peace, seconds: 18)
        let ended = await killer.output
        Self.say("ended in the middle of making: \(tally.said); \(ended) processes ended")
        for (why, count) in tally.whys.sorted(by: { $0.key < $1.key }) { Self.say("  refused \(count) times: \(why)") }
        checks.record("boxes were ended in the middle of their making (\(tally.refused), of \(tally.refused + tally.made))", tally.refused >= 5 && (Int(ended) ?? 0) >= 5)
        // One can be ended the moment it's whole, before it's looked at: it's no box any more, and none that isn't whole.
        for ended in tally.ended { Self.say("  made, and ended before it was looked at: \(ended)") }
        for different in tally.different { Self.say("  made, but NOT WHOLE: \(different.prefix(1500))") }
        for unclear in tally.unclear { Self.say("  unclear: \(unclear.prefix(1500))") }
        let whole = tally.made - tally.ended.count - tally.different.count - tally.unclear.count
        checks.record("and those that were made are whole (\(whole)), or were ended before they were looked at (\(tally.ended.count))",
                      whole >= 20 && tally.different.isEmpty && tally.unclear.isEmpty)
        await checkNothingLeft(engine, "after those", mountsBefore: mountsBefore, &checks)
        let last = await makeMany(engine, peace, seconds: 1)
        checks.record("then boxes are made as before (\(last.said))", last.made > 0 && last.refused == 0 && last.different.isEmpty && last.unclear.isEmpty && last.ended.isEmpty)
    }

    // MARK: 7. The end

    private func checkEnd(_ rig: TrialRig, stopOff: Double, _ checks: inout Checks) async throws {
        Self.say("the stop with boxes off took \(Self.seconds(stopOff))")
        rig.boxes = ContainerBoxes()
        for (what, within, soon) in [("a quit", stopOff + 10, false), ("TERM", 30.0, true)] {
            let engine = try await rig.startEngine(name: Self.layoutName)
            for session in [Self.session, Self.other] { _ = await Self.exec(engine, "group", Self.sh(BoxScripts.group, session)) }
            let made = await makeFour(engine, &checks)
            let disk = try engine.context.locate().rootfs
            let lines = rig.logLines().count
            let began = Date()
            await engine.leave(soon: soon)
            let took = Date().timeIntervalSince(began)
            let header = DiskHeader.read(disk)
            let new = Array(rig.logLines().dropFirst(lines))
            checks.record("\(what) with four boxes at work: stopped in \(Self.seconds(took)), of at most \(Self.seconds(within))", made.count == 4 && took < within)
            checks.record("\(what): its disk is clean, with no errors", header.map { $0.clean && $0.errors == 0 } ?? false)
            checks.record("\(what): no warning in the log", !new.contains { $0.contains("warning:") })

            let next = try await rig.startEngine(name: Self.layoutName)
            let boxes = await next.boxes() ?? []
            checks.record("\(what): at the next start the four are there, and don't run",
                          boxes.filter { ["one", "two"].contains($0.name) }.count == 4 && !boxes.contains(where: \.running))
            let kept = await Self.exec(next, "kept", Self.sh("cat \(Self.boxesFolder)/*-one/work/kept \(Self.boxesFolder)/*-two/work/kept | grep -c '^kept$'"))
            checks.record("\(what): with what was written in them (\(kept.output) of 4)", kept.output == "4")
            _ = await next.stop()
        }
    }

    // MARK: 8. Cost

    private func checkBoxCost(_ rig: TrialRig, _ checks: inout Checks) async throws {
        var on: [Double] = [], off: [Double] = []
        for _ in 0..<3 {
            rig.boxes = nil
            off.append(try await rig.timedStart(name: Self.layoutName, disks: []))
            rig.boxes = ContainerBoxes()
            on.append(try await rig.timedStart(name: Self.layoutName, disks: []))
        }
        let show: ([Double]) -> String = { $0.map { String(format: "%.2f s", $0) }.joined(separator: ", ") }
        Self.say("a container's start with boxes on: \(show(on)); off: \(show(off))")
        checks.record("three starts with boxes on and three with them off", on.count == 3 && off.count == 3)
        try await withBoxes(rig) { engine in
            _ = await Self.exec(engine, "group", Self.sh(BoxScripts.group, Self.session))
            var times: [Double] = []
            for number in 0..<10 {
                let began = Date()
                _ = try await engine.makeBox("time-\(number)", session: Self.session)
                times.append(Date().timeIntervalSince(began))
            }
            Self.say("a box's start, ten times: \(times.map { String(format: "%.0f ms", $0 * 1000) }.joined(separator: ", "))")
            checks.record("ten boxes made, the slowest in \(Self.seconds(times.max() ?? 0))", times.count == 10)
        }
    }

    // MARK: Helpers

    /// A container up while `body` runs; how long its stop took.
    @discardableResult
    private func withBoxes(_ rig: TrialRig, name: String = DiskTrial.layoutName, linux: URL? = nil, body: (ContainerEngine) async throws -> Void) async throws -> Double {
        let engine = try await rig.startEngine(name: name, linux: linux)
        do {
            try await body(engine)
        } catch {
            _ = await engine.stop()
            throw error
        }
        let began = Date()
        _ = await engine.stop()
        return Date().timeIntervalSince(began)
    }

    private static func sh(_ script: String, _ arguments: String...) -> [String] { ["/bin/sh", "-c", script, "sh"] + arguments }

    private static func seconds(_ value: Double) -> String { String(format: "%.1f s", value) }

    /// Why what `BoxScripts.look` said can't be compared; nil when it can: it looked, and once.
    private static func unclear(_ said: (status: Int32, output: String, ran: Bool)) -> String? {
        guard said.ran, said.status == 0 else { return "it couldn't be looked at (\(said.status))" }
        let looks = said.output.split(separator: "\n").filter { $0.hasPrefix("names: ") }.count
        return looks == 1 ? nil : "what was said is of \(looks) looks"
    }

    /// The mounts in what `BoxScripts.look` said.
    private static func mounts(_ said: String) -> [Substring] { said.split(separator: "\n").filter { $0.hasPrefix("/") } }

    /// What `BoxScripts.look` says of a box that is there; nil when it can't be compared.
    private static func look(_ engine: ContainerEngine, _ process: Int, end: Bool = false) async -> String? {
        let looked = await exec(engine, "look", sh(BoxScripts.look, "\(process)", end ? "end" : ""))
        return unclear(looked) == nil && looked.output.contains("there: yes") ? looked.output : nil
    }

    /// A line for each thing a script of BoxScripts' looked at.
    private func record(_ what: String, _ said: (status: Int32, output: String, ran: Bool), _ checks: inout Checks) async {
        var ended = false
        for line in said.output.split(separator: "\n") {
            if line == "end" { ended = true } else if line.hasPrefix("1 ") || line.hasPrefix("0 ") {
                checks.record("\(what): \(line.dropFirst(2))", line.hasPrefix("1 "))
            } else {
                Self.say("  \(what) said: \(line)")
            }
        }
        checks.record("\(what): all of it was looked at", said.ran && ended)
    }
}

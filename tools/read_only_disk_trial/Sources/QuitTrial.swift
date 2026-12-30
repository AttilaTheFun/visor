// The end of Visor with a real container (--quit): its engine is asked to
// leave, as the app's quit, its relaunch and TERM ask it, and its disk's
// header is read from the file before and after. Each case's data is written
// to the container's own disk without a sync, and read back at the next start.
//
// 1. An ordinary quit.
// 2. A quit with much unwritten: a big file, thousands of small ones, and a
//    process still writing.
// 3. A quit while a Stop is under way.
// 4. TERM while a quit is under way.
// 5. TERM by itself, with as much unwritten as in 2.
//
// The engine alone, in this process: no Visor Server, no launch agent.

import Foundation
import VisorContainer
import VisorContainerCore

extension DiskTrial {
    private static let folder = "/var/tmp/quit-trial"

    private struct QuitCase {
        var id: String
        var what: String
        var bigMiB = 20
        var smallFiles = 100
        var keepsWriting = false
        /// The longest it may take: its limits, and a little for the VM.
        var within: Double
        var end: @Sendable (ContainerEngine) async -> Void
    }

    func runQuitChecks(_ rig: TrialRig, _ checks: inout Checks) async throws {
        let much = options.unwrittenMiB
        let cases = [
            QuitCase(id: "ordinary", what: "an ordinary quit", within: 170) { await $0.leave(soon: false) },
            QuitCase(id: "slow", what: "a quit with much unwritten", bigMiB: much, smallFiles: 20_000, keepsWriting: true,
                     within: 170) { await $0.leave(soon: false) },
            QuitCase(id: "during-stop", what: "a quit during a Stop", bigMiB: much, within: 240) { engine in
                async let stop: Void = { _ = await engine.stop() }()
                try? await Task.sleep(for: .milliseconds(100))
                await engine.leave(soon: false)
                await stop
            },
            QuitCase(id: "term-during-quit", what: "TERM during a quit", bigMiB: much, within: 170) { engine in
                async let quit: Void = engine.leave(soon: false)
                try? await Task.sleep(for: .milliseconds(100))
                await engine.leave(soon: true)
                await quit
            },
            QuitCase(id: "term", what: "TERM by itself with much unwritten", bigMiB: much, smallFiles: 20_000, keepsWriting: true,
                     within: 30) { await $0.leave(soon: true) },
        ]
        var last: (what: String, id: String, hashes: String)?
        for one in cases {
            Self.say("---- \(one.what)")
            let engine = try await rig.startEngine(name: "quit")
            if let last { await readBack(engine, last, &checks) }
            guard let hashes = await write(engine, one, &checks) else {
                _ = await engine.stop()
                last = nil
                continue
            }
            try await end(engine, one, rig, &checks)
            last = (one.what, one.id, hashes)
        }
        guard let last else { return }
        Self.say("---- a last start, to read back")
        let engine = try await rig.startEngine(name: "quit")
        await readBack(engine, last, &checks)
        _ = await engine.stop()
    }

    /// Writes the case's files, not synced; their hashes.
    private func write(_ engine: ContainerEngine, _ one: QuitCase, _ checks: inout Checks) async -> String? {
        // Hashed on the way in: a second look would give the kernel time to
        // write them out.
        let script = """
            set -e
            rm -rf \(Self.folder); mkdir -p \(Self.folder)/\(one.id)/small; cd \(Self.folder)/\(one.id)
            i=0; while [ $i -lt \(one.smallFiles) ]; do echo "\(id) $i" > small/$i; i=$((i+1)); done
            small=$(find small -type f | sort | xargs cat | sha256sum | cut -d' ' -f1)
            big=$(head -c \(one.bigMiB)M /dev/urandom | tee big | sha256sum | cut -d' ' -f1)
            echo "$big $small"
            """
        let wrote = await Self.exec(engine, "write", ["/bin/sh", "-c", script])
        let onDisk = await Self.exec(engine, "place", ["/bin/sh", "-c", "stat -f -c %T \(Self.folder)"])
        let good = wrote.ran && wrote.status == 0 && wrote.output.split(separator: " ").count == 2 && onDisk.output.hasPrefix("ext")
        checks.record("\(one.what): \(one.bigMiB) MiB and \(one.smallFiles) files written to the container's own disk (\(onDisk.output))", good)
        guard good else {
            Self.say("it said: \(wrote.output)")
            return nil
        }
        if one.keepsWriting {
            // Never waited for: the end has to end it.
            let writer = "cd \(Self.folder); while :; do head -c 64M /dev/zero > writing; done"
            let began = try? await engine.exec(ContainerExec(id: "writer-\(id)-\(one.id)", arguments: ["/bin/sh", "-c", writer]))
            checks.record("\(one.what): a process is still writing", began != nil)
        }
        let unwritten = await Self.exec(engine, "dirty", ["/bin/sh", "-c", "grep -E '^(Dirty|Writeback):' /proc/meminfo | tr -s ' ' | tr '\\n' ' '"])
        Self.say("unwritten in the guest: \(unwritten.output)")
        return wrote.output
    }

    private func end(_ engine: ContainerEngine, _ one: QuitCase, _ rig: TrialRig, _ checks: inout Checks) async throws {
        let disk = try engine.context.locate().rootfs
        let before = DiskHeader.read(disk)
        Self.say("header before: \(Self.said(before))")
        checks.record("\(one.what): before it the disk is in use", before.map { !$0.clean } ?? false)
        let lines = rig.logLines().count
        let began = ContinuousClock.now
        await one.end(engine)
        let took = ContinuousClock.now - began
        // As it is when Visor's process would end.
        let after = DiskHeader.read(disk)
        let seconds = Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18
        let new = Array(rig.logLines().dropFirst(lines))
        Self.say("header after:  \(Self.said(after)); it took \(seconds.formatted(.number.precision(.fractionLength(1)))) s")
        for line in new { Self.say("  log: \(line)") }
        checks.record("\(one.what): the disk is clean, with no errors", after.map { $0.clean && $0.errors == 0 } ?? false)
        checks.record("\(one.what): the log says so", new.contains { $0.contains(": its disk is clean") })
        checks.record("\(one.what): one stop, however many asked", new.filter { $0.contains(": stopping (") }.count == 1)
        checks.record("\(one.what): no warning in the log", !new.contains { $0.contains("warning:") })
        checks.record("\(one.what): within \(Int(one.within)) s", seconds < one.within)
    }

    private func readBack(_ engine: ContainerEngine, _ last: (what: String, id: String, hashes: String), _ checks: inout Checks) async {
        let script = """
            cd \(Self.folder)/\(last.id) || exit 1
            echo "$(sha256sum < big | cut -d' ' -f1) $(find small -type f | sort | xargs cat | sha256sum | cut -d' ' -f1)"
            """
        let read = await Self.exec(engine, "read-back", ["/bin/sh", "-c", script])
        checks.record("\(last.what): all that was written is there at the next start", read.ran && read.status == 0 && read.output == last.hashes)
    }

    private static func said(_ header: DiskHeader?) -> String {
        guard let header else { return "can't be read" }
        return "\(header.clean ? "clean" : "in use or not unmounted cleanly"), \(header.hasJournal ? "with" : "without") a journal, "
            + "\(header.errors) errors, last written \(Date(timeIntervalSince1970: TimeInterval(header.written)).formatted(.iso8601))"
    }
}

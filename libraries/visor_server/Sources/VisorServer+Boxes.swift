// make_box, a Sessions container agent's (docs/containers.md, "Boxes"): it
// names a box, and Visor's engine makes it. Offered only where the owner
// turned boxes on, to an agent in the Sessions container alone, by the
// driver's word of which agent asks. A box that runs counts as its session's
// work: an update and a restart when idle wait for it.

import Foundation
import VisorProtocol

extension VisorServer {
    /// `session`, where its agent `agent` may make boxes; else nil.
    func boxMaker(session: String, agent: String) -> SessionRecord? {
        guard settings.container?.boxes != nil, let record = self.session(session), !record.info.archived, !agent.isEmpty,
              container(of: record) == .sessions, let move = record.move, move.agent.lowercased() == agent.lowercased(),
              containerRunner.container(of: agent) == .sessions else { return nil }
        return record
    }

    /// The folders a box of `agent`'s would see; nil: it can make none, so
    /// has no such tool.
    package func boxFolders(session: String, agent: String) -> [String]? {
        boxMaker(session: session, agent: agent) == nil ? nil : settings.container?.boxes?.shown
    }

    /// make_box, asked by the agent `agent` of `session` (both the driver's
    /// word, from its token).
    package func answerMakeBox(fields: [String: JSONValue], session: String, agent: String?) async -> (ok: Bool, text: String) {
        guard let agent, let record = boxMaker(session: session, agent: agent), let engine = sessionsContainer else {
            return (false, "This session can't make a box: that's for an agent in the Sessions container, where the computer's owner has turned boxes on in Settings.")
        }
        guard let name = fields["name"]?.string, !name.isEmpty else { return (false, "make_box needs `name`: 1 to 40 of a-z, 0-9 and “-”.") }
        do {
            let made = try await engine.makeBox(name, session: record.info.id)
            Self.log("container: \(record.info.title) (\(record.info.id)) made the box \(name)")
            await refreshBoxes()
            return (true, Self.boxMade(name, made))
        } catch {
            return (false, "\(error)")
        }
    }

    nonisolated static func boxMade(_ name: String, _ made: (folder: String, process: Int)) -> String {
        """
        The box "\(name)" runs. Its first process is \(made.process); its files are in \(made.folder).
        Run something in it: nsenter -t \(made.process) -U -m -p -n -i -u <program> <arguments>
        Start the program that is to be its first, once: write its path and arguments, each ended by a zero byte, to /proc/\(made.process)/root/run/box/start. What it says is in /proc/\(made.process)/root/run/box/second/log.
        End the box: kill -9 \(made.process)
        """
    }

    /// Whether there may be boxes: turned off, those that run do so until
    /// they end, and count for as long.
    private var mayHaveBoxes: Bool { settings.container?.boxes != nil || !runningBoxes.isEmpty }

    /// Asked again after a while, not at each look at the settings.
    func lookAtBoxes() {
        guard mayHaveBoxes else { return }
        guard boxesLookedAt.map({ ContinuousClock.now - $0 > .seconds(5) }) ?? true else { return }
        boxesLookedAt = .now
        Task { await refreshBoxes() }
    }

    /// The boxes that run now, kept. Only this server makes one, and looks
    /// after each: so at most one that has ended since is still among them.
    /// `measured`, with what each session's take, for the question before
    /// one is deleted.
    func refreshBoxes(measured: Bool = false) async {
        guard let engine = sessionsContainer else {
            runningBoxes = []
            return
        }
        if measured { boxesMeasuredAt = .now }
        // Not told in time: what was known stays.
        guard let boxes = await engine.boxes(measured: measured) else { return }
        runningBoxes = boxes.filter(\.running)
        boxesLookedAt = .now
        // Stopped, it lists none, and theirs are on its disk all the same.
        guard measured, await engine.status().state == .running else { return }
        let sizes = Dictionary(grouping: boxes, by: \.session).mapValues { $0.reduce(0) { $0 + ($1.bytes ?? 0) } }
        let changed = sessions.filter { $0.info.boxBytes != sizes[$0.info.id] }
        for record in changed { record.info.boxBytes = sizes[record.info.id] }
        if !changed.isEmpty { broadcastSessions() }
    }

    /// Their sizes, every ten minutes while boxes are on.
    func measureBoxesWhenDue() {
        guard mayHaveBoxes, boxesMeasuredAt.map({ ContinuousClock.now - $0 > .seconds(600) }) ?? true else { return }
        boxesMeasuredAt = .now
        Task { await refreshBoxes(measured: true) }
    }

    /// The sessions with a box that runs.
    func sessionsWithBoxes() -> [SessionRecord] {
        let owners = Set(runningBoxes.map(\.session))
        guard !owners.isEmpty else { return [] }
        return sessions.filter { owners.contains($0.info.id) && !$0.info.archived }
    }

    /// The boxes of an archived session ended, or a deleted one's deleted.
    func leaveBoxes(of record: SessionRecord, delete: Bool) {
        guard mayHaveBoxes || record.info.boxBytes != nil, let engine = sessionsContainer else { return }
        let id = record.info.id
        Task {
            if delete { await engine.deleteBoxes(of: id) } else { await engine.endBoxes(of: id) }
            await refreshBoxes(measured: !delete)
        }
    }
}

// A session whose agent ended at work: its next agent is told, first of all,
// that its turn was cut short and why, or what it had in the background is
// gone. Without it the session sits idle as if it had finished.

import Foundation

extension VisorServer {
    /// How many agents of a session may end at work in a row, none finishing
    /// a turn: the next isn't sent back to that work.
    static let cutOffsAllowed = 3

    /// Waits, two seconds at most, for the last words of `record`'s agent: its
    /// process may be seen to end before they're read.
    func hearOut(_ record: SessionRecord) async {
        guard let process = record.process as? HandingBackProcess else { return }
        let until = ContinuousClock.now + .seconds(2)
        while !process.heardOut, ContinuousClock.now < until { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// `end` kept with `record`, for its next agent.
    func owe(_ end: AgentEnd, to record: SessionRecord) {
        record.interrupted = end.cut
        record.lostBackground = end.background
        record.cutOffWhy = end.why
        record.cutOffs = !end.cut ? 0 : end.finishedATurn ? 1 : record.cutOffs + 1
    }

    /// What `record` is owed put first in its queue, once: its container
    /// stopped under it, or its agent ended by itself.
    func tellWhatItIsOwed(_ record: SessionRecord, containerStopped: Bool = false) {
        let why = record.cutOffWhy
        record.cutOffWhy = nil
        if containerStopped {
            record.cutOffs = 0
        } else if record.interrupted, record.cutOffs >= Self.cutOffsAllowed {
            let words = "Its agent ended \(record.cutOffs) times in a row in the middle of its work" + (why.map { ": \($0)" } ?? ".")
                + " It has been started again, and isn't sent back to that work by itself: say how it should go on."
            Self.log("\(record.info.title) (\(record.info.id)): \(words)")
            record.nudged()
            record.cutOffs = 0
            broadcast(record.apply(.notice(Self.dated(words))), session: record)
            saveArchive()
            return
        }
        let nudge = record.interrupted
            ? Self.cutNudge(containerStopped ? Self.containerNudge : Self.endedNudge(why), losing: record.lostBackground)
            : record.lostBackground.isEmpty ? nil
            : Self.backgroundNudge(record.lostBackground, when: containerStopped
                ? "The container you run in restarted, and your agent with it" : "Your process ended and was started again")
        guard let nudge else { return }
        record.nudged()
        record.enqueue(nudge, images: [], first: true, origin: .system)
        saveArchive()
        broadcastSessions()
    }
}

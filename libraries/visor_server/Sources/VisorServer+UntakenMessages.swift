// Words handed to an agent that went before its log had them — it exited
// as it started (its container gone, say), or was replaced mid-turn — were
// never taken: no later agent has them. They stop showing as delivered at
// once (SessionRecord.agentWent), and once the log has had a few seconds to
// catch up, the session names the ones never written, to be said again,
// rather than show them under every later turn as on their way.
//
// And of words the agent did take, whose row in the log wasn't recognised
// (letGoOfTaken): they'd be shown so for as long as the agent runs.

import Foundation
import VisorProtocol

extension VisorServer {
    /// How long the log is given to write what a gone agent was handed.
    static var untakenGrace: Duration = .seconds(10)

    /// After the session's agent went: what it never took is looked for
    /// once the log has caught up, and the session says so.
    func noteAgentWent(_ record: SessionRecord) {
        guard record.agentWent() else { return }
        let grace = Self.untakenGrace
        Task {
            try? await Task.sleep(for: grace)
            guard sessions.contains(where: { $0 === record }) else { return }
            let untaken = record.dropUntaken(after: grace)
            guard let words = Self.untakenNotice(untaken, inbox: record.mailbox.inbox) else { return }
            Self.log("session \(record.info.title): its agent went before it took \(untaken.count) message(s)")
            broadcast(record.apply(.notice(words)), session: record)
        }
    }

    /// At a turn's end with words the log hasn't written: once the agent has
    /// been idle for three graces on end, and says it has begun everything
    /// it was sent, they're no longer on their way. One its agent may still
    /// begin is never let go of.
    func letGoOfTaken(_ record: SessionRecord) {
        guard record.unwritten.contains(where: { $0.orphaned == nil && !SessionRecord.isCommand($0.text) }) else {
            return record.process.keepLost([])
        }
        let ended = ContinuousClock.now, turns = record.turnsEnded, grace = Self.untakenGrace * 3
        Task {
            try? await Task.sleep(for: grace)
            guard sessions.contains(where: { $0 === record }), !record.info.busy, record.turnsEnded == turns,
                  let lost = record.process.lostSends() else { return }
            let before = record.unwritten.count
            let (untold, stillLost) = record.letGoOfTaken(handedBefore: ended, lost: lost)
            record.process.keepLost(stillLost)
            let gone = before - record.unwritten.count
            if gone > 0 { Self.log("session \(record.info.title): let go of \(gone) message(s) its agent has and its log wasn't seen to write") }
            guard let words = Self.untakenNotice(untold, inbox: record.mailbox.inbox, lost: true) else { return }
            broadcast(record.apply(.notice(words)), session: record)
        }
    }

    /// What the session says of these turns its agent never took, if
    /// anything: the person's words are to be said again; another session's
    /// message is in the inbox still, for the agent to read again. Nothing
    /// of a command its log may never write (`/goal`), nor of what the
    /// server itself said (a restart's nudge). `lost`: whether it took them
    /// isn't known, its connection having dropped as they were sent.
    static func untakenNotice(_ turns: [String], inbox: [MailMessage], lost: Bool = false) -> String? {
        let why = lost ? "The connection to the agent dropped, and it may not have" : "The agent ended before it took"
        var said: [String] = [], senders: [String] = []
        for turn in turns {
            // Several that waited go over as one turn.
            var rest = turn
            for message in inbox {
                guard let range = rest.range(of: Mailbox.turn(of: message)) else { continue }
                rest.removeSubrange(range)
                senders.append(message.from.sessionName.isEmpty ? message.from.session : message.from.sessionName)
            }
            said += rest.components(separatedBy: SessionRecord.joinedSeparator)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !SessionRecord.isCommand($0) && !$0.hasPrefix("[Visor") }
        }
        var notices: [String] = []
        if !said.isEmpty {
            let quoted = said.map { "“" + ($0.count > 60 ? String($0.prefix(60)) + "…" : $0) + "”" }.joined(separator: ", ")
            notices.append("\(why) \(quoted): say \(said.count == 1 ? "it" : "them") again\(lost ? " if it doesn't answer" : "").")
        }
        if !senders.isEmpty {
            let one = senders.count == 1
            notices.append("\(why) \(one ? "a message" : "messages") from \(senders.map { "“\($0)”" }.joined(separator: ", ")): "
                + "ask it to read \(one ? "it" : "them") again in its inbox.")
        }
        return notices.isEmpty ? nil : notices.joined(separator: " ")
    }
}

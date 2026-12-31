// Agents' inboxes and outboxes (docs/agent-mail.md). A message from one
// session to another goes into the other's inbox, and a copy into the
// sender's outbox. The other agent is not handed the message as a turn of
// the user's: it is told, in a turn of one line, how many messages wait
// unread, and reads them with read_inbox. A session whose agent may not
// have read_inbox yet (one a launch before this one started, still
// running under its host) is handed the message as before, headed with
// who sent it.

import Foundation
import VisorProtocol

extension VisorServer {
    /// A message for `target` from another session, here or (`computer`
    /// set) on another server, by `messageID` (the relay's, for a message
    /// carried here). Into the inbox when its agent reads mail, else as a
    /// turn headed with its sender. Whether the agent was working.
    /// `marked`: one the agent wrote as words (AgentMessageMarkers), handed
    /// over as a turn beginning `@@from`, never into the inbox.
    func mail(_ text: String, from sender: RelayEndpoint, to target: SessionRecord, messageID: String, here: Bool,
              marked: Bool = false, file: MailFile? = nil) -> Bool {
        let now = Date().timeIntervalSince1970
        let to = RelayEndpoint(server: id, serverName: hostName, session: target.info.id, sessionName: target.displayName)
        let message = MailMessage(id: messageID, from: sender, to: to, text: text, sent: now, state: .delivered, changed: now, file: file)
        let busy = target.info.busy
        // The sender's copy, when the sender is here; one on another
        // server keeps its own.
        if here, let source = session(sender.session) { source.mailbox.send(message) }
        // To a session a wrapper drives: a turn beginning `@@from`, and in
        // its inbox until that turn begins, so an agent at work can read it
        // sooner.
        if target.driven {
            target.mailbox.receive(message)
            handOver(message, to: target)
        } else if marked {
            deliver(Mailbox.turn(of: message), to: target, origin: .mail)
        } else if target.takesMail {
            target.mailbox.receive(message)
            notifyMail(target)
        } else {
            deliver(Self.agentMessageHeader(from: sender, to: to) + "\n\n" + message.words, to: target, origin: .mail)
        }
        saveArchive()
        broadcastSessionsSoon()
        return busy
    }

    /// The agent told how many messages wait unread. One notice waiting in
    /// its queue is enough: it counts what is unread when its turn comes
    /// (SessionRecord.takeNextQueued).
    func notifyMail(_ target: SessionRecord) {
        guard !target.driven, target.mailbox.unread > 0, !target.info.queued.contains(where: Mailbox.isNotice) else { return }
        deliver(Mailbox.notice(unread: target.mailbox.unread), to: target, origin: .mail)
    }

    /// An unread message in a driven session's inbox, as a turn beginning
    /// `@@from`. Read once the turn begins; while it waits in the queue,
    /// unread, and read_inbox gives it instead (readInbox).
    private func handOver(_ message: MailMessage, to record: SessionRecord) {
        deliver(Mailbox.turn(of: message), to: record, origin: .mail)
        if !record.queuedMail.contains(message.id) { markRead([message.id], in: record) }
    }

    /// Messages of the session's inbox its agent now has, and their senders
    /// told: in the outbox of one here, by a receipt to another server.
    func markRead(_ ids: [String], in record: SessionRecord) {
        guard !ids.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        tellRead(record.mailbox.read(ids, at: now), at: now)
        saveArchive()
        broadcastSessionsSoon()
    }

    private func tellRead(_ messages: [MailMessage], at now: Double) {
        for message in messages {
            if isThisServer(message.from.server) {
                session(message.from.session)?.mailbox.update(sent: message.id, to: .read, at: now)
            } else {
                sendReadReceipt(for: message, at: now)
            }
        }
    }

    /// Messages the person took out of the session's queue: its agent isn't
    /// given them any more, and a sender here learns why.
    func withdraw(_ ids: [String], from record: SessionRecord) {
        let now = Date().timeIntervalSince1970
        for id in ids {
            guard let index = record.mailbox.inbox.firstIndex(where: { $0.id == id }) else { continue }
            let message = record.mailbox.inbox.remove(at: index)
            guard isThisServer(message.from.server) else { continue }
            session(message.from.session)?.mailbox.update(sent: id, to: .failed,
                                                          problem: "taken out of the session's queue before its agent read it", at: now)
        }
    }

    /// What an answer to an agent ends with while messages wait for it: its
    /// turn may be long, and it is told of them otherwise only at its end.
    func waitingMailNote(for caller: SessionRecord) -> String {
        let unread = caller.mailbox.unread
        guard unread > 0 else { return "" }
        return "\n\n[Visor: \(unread) message\(unread == 1 ? " is" : "s are") waiting for you; read \(unread == 1 ? "it" : "them") with read_inbox]"
    }

    /// A session a runner's agent now runs: the messages waiting unread in
    /// its inbox handed over as turns beginning `@@from`, as new ones are,
    /// but for those whose turn waits in its queue already; a notice of
    /// them waiting there dropped.
    func handOverInbox(_ record: SessionRecord) {
        record.dropQueued(where: Mailbox.isNotice)
        let queued = Set(record.queuedMail)
        let waiting = record.mailbox.inbox.filter { $0.unread && !queued.contains($0.id) }
        guard !waiting.isEmpty else { return }
        for message in waiting { handOver(message, to: record) }
        Self.log("\(record.info.title): \(waiting.count) unread message\(waiting.count == 1 ? "" : "s") handed over as turns")
        saveArchive()
        broadcastSessionsSoon()
    }

    /// read_inbox: the inbox's messages, oldest first, each headed with who
    /// sent it and how to answer; those unread are marked read, and a
    /// sender here learns it in its outbox. One that waits in the queue as a
    /// turn is taken out of it: the agent has it now. `text` "all" asks for the read
    /// ones too; `rows`, how many (1 to 50, 10 by default). None to an agent
    /// told to stop, in its last seconds: they are the next one's.
    func readInbox(_ ask: Envelope, caller: SessionRecord) -> Envelope {
        var reply = Envelope(type: "agent_result")
        reply.id = ask.id
        if caller.driven, caller.info.agentState != .running {
            reply.text = "This session's agent is being started or stopped: its messages wait for it. Try again in a moment."
            return reply
        }
        let all = ask.text == "all"
        let now = Date().timeIntervalSince1970
        let queued = Set(caller.queuedMail)
        let read = caller.mailbox.read(unreadOnly: !all, count: max(1, min(ask.rows ?? 10, 50)), at: now)
        let newlyRead = read.messages.filter { read.newlyRead.contains($0.id) }
        for message in newlyRead where queued.contains(message.id) { caller.unqueue(Mailbox.turn(of: message)) }
        tellRead(newlyRead, at: now)
        if !read.newlyRead.isEmpty {
            saveArchive()
            broadcastSessionsSoon()
        }
        guard !read.messages.isEmpty else {
            // What was given in a turn that was then stopped isn't lost.
            let lately = caller.mailbox.inbox.count { $0.state == .read && now - $0.changed < 3600 }
            reply.text = all ? "Your inbox is empty." : "No unread messages." + (lately == 0 ? ""
                : " \(lately) \(lately == 1 ? "was" : "were") read in the last hour: read_inbox with unread_only false gives the latest again.")
            return reply
        }
        let left = caller.mailbox.unread
        reply.text = read.messages.map { message in
            "Message \(message.id), sent \(Self.mailTime(message.sent)):\n"
                + Self.agentMessageHeader(from: message.from, to: message.to) + "\n\n" + message.text
                + (message.file.map { "\n\n" + message.note(of: $0, at: now) } ?? "")
        }.joined(separator: "\n\n---\n\n") + (left > 0 ? "\n\n(\(left) more unread: read_inbox again.)" : "")
        return reply
    }

    /// read_outbox: what this session sent, oldest first, and what became
    /// of each. `rows`, how many (1 to 50, 10 by default).
    func readOutbox(_ ask: Envelope, caller: SessionRecord) -> Envelope {
        var reply = Envelope(type: "agent_result")
        reply.id = ask.id
        let now = Date().timeIntervalSince1970
        let sent = caller.mailbox.outbox.suffix(max(1, min(ask.rows ?? 10, 50)))
        guard !sent.isEmpty else {
            reply.text = "Your outbox is empty."
            return reply
        }
        reply.text = sent.map { message in
            let to = "“\(message.to.sessionName.isEmpty ? message.to.session : message.to.sessionName)” (\(message.to.session)) on \(message.to.serverName)"
            let words = message.text.count > 300 ? String(message.text.prefix(300)) + "…" : message.text
            return "Message \(message.id) to \(to), sent \(Self.mailTime(message.sent)): \(Self.describe(message))\n\(words)"
                + (message.file.map { "\nIts file: \($0.described), \($0.state(at: now))." } ?? "")
        }.joined(separator: "\n\n")
        return reply
    }

    /// A message this session sent, by its id, as message_status tells it.
    func mailStatus(_ ask: Envelope, caller: SessionRecord) -> Envelope? {
        guard let key = ask.messageID, let message = caller.mailbox.outbox.last(where: { $0.id == key }) else { return nil }
        var reply = Envelope(type: "agent_result")
        reply.id = ask.id
        reply.messageID = key
        let to = "“\(message.to.sessionName.isEmpty ? message.to.session : message.to.sessionName)” (\(message.to.session)) on \(message.to.serverName)"
        // Here, and waiting as a turn: when it goes over.
        let waits = isThisServer(message.to.server) && message.state == .delivered && session(message.to.session)?.queuedMail.contains(key) == true
        reply.text = "Message \(message.id) to \(to): "
            + (waits ? "unread, its agent is working: it takes it when its turn ends, or sooner with read_inbox" : Self.describe(message))
        return reply
    }

    /// What became of a message sent elsewhere, from the relay, in the
    /// sender's outbox.
    func noteMailOutcome(_ record: RelayRecord) {
        guard record.message.kind == .send, let source = session(record.message.from.session) else { return }
        let state: MailMessage.State? = switch record.status {
        case .waiting: nil
        case .sent, .queued: .delivered
        case .read: .read
        case .failed: .failed
        case .expired: .expired
        }
        guard let state else { return }
        if source.mailbox.update(sent: record.message.id, to: state, problem: state == .failed ? record.result : nil, at: record.updated) {
            saveArchive()
            broadcastSessionsSoon()
        }
    }

    /// Word to a message's sender on another server that it was read, as a
    /// relay message of its own (`receipt`), carried as any other. Only to
    /// a server reported at 0.47 or later, which knows one.
    func sendReadReceipt(for message: MailMessage, at now: Double) {
        guard let server = reportedServers().first(where: { $0.server.id == message.from.server })?.server,
              Self.knowsReceipts(server.version) else { return }
        enqueueRelay(RelayMessage(id: UUID().uuidString.lowercased(), kind: .receipt, from: message.to, to: message.from,
                                  text: message.id, created: now, expires: now + Self.relayLifetime))
    }

    /// A read receipt carried here: the message it names read, in the
    /// outbox of the session that sent it.
    func takeReadReceipt(_ receipt: RelayMessage) -> RelayReceipt {
        guard let sender = session(receipt.to.session) else {
            return RelayReceipt(message: receipt.id, outcome: .failed, text: "No session \(receipt.to.session) here.")
        }
        if sender.mailbox.update(sent: receipt.text, to: .read, at: receipt.created) {
            saveArchive()
            broadcastSessionsSoon()
        }
        return RelayReceipt(message: receipt.id, outcome: .sent, text: "")
    }

    /// Whether a server of this version (MAJOR.MINOR.BUILD) takes read
    /// receipts: 0.47 and later.
    static func knowsReceipts(_ version: String?) -> Bool {
        let parts = (version ?? "").split(separator: ".").compactMap { Int($0.prefix { $0.isNumber }) }
        guard parts.count >= 2 else { return false }
        return parts[0] > 0 || parts[1] >= 47
    }

    private static func describe(_ message: MailMessage) -> String {
        switch message.state {
        case .waiting: "waiting for a Visor client connected to both computers to carry it"
        case .delivered: "delivered, not known to be read"
        case .read: "read"
        case .failed: "not taken" + (message.problem.map { ": \($0)" } ?? "")
        case .expired: "expired: no Visor client carried it within a day"
        }
    }

    private static func mailTime(_ seconds: Double) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: seconds))
    }
}

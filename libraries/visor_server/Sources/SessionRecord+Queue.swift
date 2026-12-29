// What the user says: put in the thread, or held until the turn ends.

import ClaudeTranscript
import Foundation
import MessageCache
import VisorProtocol

extension SessionRecord {
    /// How long, and how many, sends' ids are kept to know one asked again.
    static let sendsKeptFor: TimeInterval = 15 * 60
    static let sendsKept = 200

    /// Whether the client's send with this id is new here, noting it: one
    /// its client sent again because the answer was lost on the way back
    /// (a connection closed under it, 26 Nov 2026) was taken already, and
    /// is not taken twice.
    func takeSend(_ id: String, now: Date = Date()) -> Bool {
        takenSends = takenSends.filter { now.timeIntervalSince($0.value) < Self.sendsKeptFor }
        guard takenSends[id] == nil else { return false }
        if takenSends.count >= Self.sendsKept, let oldest = takenSends.min(by: { $0.value < $1.value })?.key {
            takenSends.removeValue(forKey: oldest)
        }
        takenSends[id] = now
        return true
    }

    /// The user's words, handed to the agent. Every agent writes them to
    /// its log, which is the transcript: they are remembered as sent until
    /// the log has them, and are no row until then.
    func appendUser(_ text: String, images: [String] = [], origin: TurnOrigin = .user) {
        error = nil
        unwritten.append(UnwrittenTurn(text: text, seen: userRows(entries, saying: text), after: entries.last?.id ?? ""))
        noteDelivered()
        // The session's summary is the latest thing said, already — but
        // never mail, which is no word to the person (latestPreview).
        let row = TranscriptEntry(id: "", role: .user, text: text)
        if !Self.isMail(row), let preview = Self.preview(of: row), preview != info.preview {
            info.preview = preview
            info.updated = Date().timeIntervalSince1970
            onInfoChanged?()
        }
    }

    /// What the agent has been handed and has not written to its log yet,
    /// while it works, as clients are told it (`delivered`): a message
    /// that left the queue is otherwise in neither the queue nor the
    /// thread until the log has it. Not the agent's own commands (`/goal`),
    /// which its log may never write.
    func noteDelivered() {
        let delivered = info.busy
            ? unwritten.filter { $0.orphaned == nil }.map(\.text).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") }
            : []
        guard delivered != info.delivered else { return }
        info.delivered = delivered
        onInfoChanged?()
    }

    /// The agent has gone (exited, or let go of): what it was handed and
    /// its log has not written, it never took — no later agent has those
    /// words. They are no longer on their way; `dropUntaken` lets go of
    /// them once the log has had time to catch up. Whether there were any.
    @discardableResult
    func agentWent() -> Bool {
        let now = ContinuousClock.now
        var any = false
        for index in unwritten.indices where unwritten[index].orphaned == nil {
            unwritten[index].orphaned = now
            any = true
        }
        noteDelivered()
        return any
    }

    /// The words an agent that went at least `grace` ago was handed and
    /// its log still hasn't written: let go of, for the user to be told
    /// (and to say them again).
    func dropUntaken(after grace: Duration) -> [String] {
        let before = ContinuousClock.now - grace
        let untaken = unwritten.filter { $0.orphaned.map { $0 <= before } ?? false }
        unwritten.removeAll { $0.orphaned.map { $0 <= before } ?? false }
        return untaken.map(\.text)
    }

    /// Words sent and not yet written are known by how many rows said them
    /// when they went: rows held no longer don't count.
    func noLongerCounts(_ rows: [TranscriptEntry]) {
        for index in unwritten.indices {
            unwritten[index].seen = max(0, unwritten[index].seen - userRows(rows, saying: unwritten[index].text))
        }
    }

    /// The words handed over before `then` to an agent that has begun all it
    /// was sent, and has been idle since: it has them, whether or not its
    /// log was seen to write them, so they're let go of. Never a command
    /// (none is shown). `lost`: those that went down a connection as it
    /// dropped, as the agent was sent them, of which that can't be known.
    /// `untold`: which of them the log doesn't have either, for the user to
    /// be told. `stillLost`: those whose turn is listed still, to be settled
    /// when it is let go of.
    func letGoOfTaken(handedBefore then: ContinuousClock.Instant, lost sent: [String]) -> (untold: [String], stillLost: [String]) {
        // Known by what was said: the agent's words may name pictures too.
        var lost = sent.map { words in (words, said: handedTurns.last { $0.forAgent == words }?.text ?? words) }
        var untold: [String] = []
        unwritten.removeAll { turn in
            guard turn.orphaned == nil, turn.handed <= then, !Self.isCommand(turn.text) else { return false }
            guard let index = lost.firstIndex(where: { $0.said == turn.text }) else { return true }
            lost.remove(at: index)
            // Its row comes after the last there was (or that one was let go of since: any left may be it).
            let since = entries.lastIndex { $0.id == turn.after }.map { entries[($0 + 1)...] } ?? entries[...]
            if userRows(Array(since), saying: turn.text) == 0 { untold.append(turn.text) }
            return true
        }
        noteDelivered()
        var listed = unwritten.map(\.text), stillLost: [String] = []
        for (words, said) in lost {
            guard let index = listed.firstIndex(of: said) else { continue }
            listed.remove(at: index)
            stillLost.append(words)
        }
        return (untold, stillLost)
    }

    /// A turn handed over, kept a while in case the agent never begins it.
    func noteHanded(_ forAgent: String, text: String, images: [String], origin: TurnOrigin) {
        handedTurns.append((forAgent, text, images, origin))
        if handedTurns.count > 20 { handedTurns.removeFirst() }
    }

    /// The turns its agent ended without beginning, in front of what waits
    /// again, for the next one. How many.
    func putBack(_ neverBegun: [String]) -> Int {
        var count = 0
        for forAgent in neverBegun.reversed() {
            guard let index = handedTurns.lastIndex(where: { $0.forAgent == forAgent }) else { continue }
            let turn = handedTurns.remove(at: index)
            if let sent = unwritten.lastIndex(where: { $0.text == turn.text }) { unwritten.remove(at: sent) }
            enqueue(turn.text, images: turn.images, first: true, origin: turn.origin)
            count += 1
        }
        noteDelivered()
        return count
    }

    /// Holds a message, its files and where it came from, until the turn
    /// ends: behind what waits already, or (`first`) ahead of it.
    func enqueue(_ text: String, images: [String] = [], first: Bool = false, origin: TurnOrigin = .user) {
        lineUpQueue()
        info.queued.insert(text, at: first ? 0 : info.queued.count)
        queuedImages.insert(images, at: first ? 0 : queuedImages.count)
        queuedOrigins.insert(origin, at: first ? 0 : queuedOrigins.count)
    }

    /// The files and origins beside the queue, one for each of its
    /// messages: what a message put there without them (or taken out
    /// alone) would leave out of step.
    func lineUpQueue() {
        if queuedImages.count != info.queued.count {
            queuedImages = info.queued.indices.map { $0 < queuedImages.count ? queuedImages[$0] : [] }
        }
        if queuedOrigins.count != info.queued.count {
            queuedOrigins = info.queued.indices.map { $0 < queuedOrigins.count ? queuedOrigins[$0] : Self.origin(of: info.queued[$0]) }
        }
    }

    /// Where words came from, told by their form alone: mail by the forms
    /// the server hands it over in, the server's own nudges by theirs, and
    /// anything else the person's.
    static func origin(of text: String) -> TurnOrigin {
        if TurnOrigin.isMail(text) { return .mail }
        return text.hasPrefix("[Visor]") ? .system : .user
    }

    /// Drops the queued messages that `drop` picks, with their files and
    /// origins.
    func dropQueued(where drop: (String) -> Bool) {
        lineUpQueue()
        for index in info.queued.indices.reversed() where drop(info.queued[index]) {
            info.queued.remove(at: index)
            queuedImages.remove(at: index)
            queuedOrigins.remove(at: index)
        }
    }

    /// The unread messages of its inbox whose turn (Mailbox.turn) waits in
    /// the queue, by id: known by their words, one queued turn for each.
    var queuedMail: [String] {
        guard mailbox.unread > 0 else { return [] }
        var turns = info.queued
        return mailbox.inbox.filter(\.unread).compactMap { message in
            guard let index = turns.firstIndex(of: Mailbox.turn(of: message)) else { return nil }
            turns.remove(at: index)
            return message.id
        }
    }

    /// Whether these words end the session's goal (`/goal clear`).
    static func clearsGoal(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "/goal clear" || trimmed.hasPrefix("/goal clear ")
    }

    /// Takes the first message from the outbox, with its files: messages go
    /// over one at a time, each as it was written, so a slash command
    /// (`/goal clear`) stays a command rather than being run into the words
    /// around it.
    ///
    /// A mail notice counts what is unread when its turn comes, and goes
    /// only if any is: messages that came while it waited are in its count,
    /// and ones read meanwhile are not.
    func takeNextQueued() -> (text: String, images: [String], origin: TurnOrigin)? {
        lineUpQueue()
        while !info.queued.isEmpty {
            let text = info.queued.removeFirst()
            let images = queuedImages.removeFirst()
            let origin = queuedOrigins.removeFirst()
            guard Mailbox.isNotice(text) else { return (text, images, origin) }
            // A runner's agent has no inbox to read: its mail comes as turns.
            if !driven, mailbox.unread > 0 { return (Mailbox.notice(unread: mailbox.unread), images, .mail) }
        }
        return nil
    }

    /// What separates the messages of one turn handed over together.
    static let joinedSeparator = "\n\n---\n\n"

    /// Whether these words are a slash command (`/compact`, `/goal clear`):
    /// handed over on their own, never joined to words around them.
    package static func isCommand(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/")
    }

    /// The messages waiting at a turn's end, as the next turn: the ones in
    /// front, oldest first, joined into one (each as it was written, so
    /// mail keeps its `@@from` header; `joinedSeparator` between them), so
    /// the agent answers them together rather than being stopped between
    /// them. A slash command goes on its own, and ends what's joined before
    /// it. Their files together; the person's turn if any of it is the
    /// person's, else mail's if any is, else the first one's.
    func takeQueuedTurn() -> (text: String, images: [String], origin: TurnOrigin)? {
        guard let first = takeNextQueued() else { return nil }
        guard !Self.isCommand(first.text) else { return first }
        var texts = [first.text], images = first.images, origins = [first.origin]
        while let next = info.queued.first, !Self.isCommand(next), let taken = takeNextQueued() {
            // A notice skipped (nothing unread) took a command with it:
            // put back, for its own turn.
            if Self.isCommand(taken.text) {
                enqueue(taken.text, images: taken.images, first: true, origin: taken.origin)
                break
            }
            texts.append(taken.text)
            images += taken.images
            origins.append(taken.origin)
        }
        let origin: TurnOrigin = origins.contains(.user) ? .user : origins.contains(.mail) ? .mail : origins[0]
        return (texts.joined(separator: Self.joinedSeparator), images, origin)
    }

    /// Drops one queued message and its files, or all of them.
    func unqueue(_ text: String?) {
        guard let text else { info.queued = []; queuedImages = []; queuedOrigins = []; return }
        lineUpQueue()
        guard let index = info.queued.firstIndex(of: text) else { return }
        info.queued.remove(at: index)
        queuedImages.remove(at: index)
        queuedOrigins.remove(at: index)
    }
}

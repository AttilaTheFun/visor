// A file with a message between two sessions on this computer
// (docs/agent-mail.md, "A file with a message"). send_message's `file` is
// copied out of the sender's own folder as it is sent, into Visor's data
// folder, which no container sees; the message names it, with its size and
// SHA-256; and take_file saves it into the recipient's own folder, when its
// agent asks, never before. Visor neither unpacks nor runs it, and what is
// in it is in no log and no trail.

import Foundation
import VisorProtocol
import VisorSystem

extension VisorServer {
    /// The largest file, and the most that waits for one session.
    nonisolated static let mailFileMost = 50_000_000
    nonisolated static let mailFilesMost = 500_000_000
    /// What stays free on a disk a file is copied to.
    nonisolated static let mailFileLeaves = 10_000_000_000
    /// How long a file waits to be taken.
    nonisolated static let mailFileKept: TimeInterval = 7 * 24 * 3600
    private static let mailFilesLook: TimeInterval = 3600

    static var mailFilesFolder: URL { storeURL.deletingLastPathComponent().appendingPathComponent("mail-files", isDirectory: true) }

    // MARK: Sending

    func answerSendFile(fields: [String: JSONValue], caller: SessionRecord) async -> (ok: Bool, text: String) {
        func refused(_ why: String) -> (ok: Bool, text: String) { (false, "Not sent: \(why).") }
        var given = Envelope(type: "agent")
        given.mode = "send"
        given.session = fields["session"]?.string
        given.server = fields["server"]?.string
        given.text = fields["text"]?.string
        // Its own id, never one the agent gave: the copy is kept by it.
        let id = UUID().uuidString.lowercased()
        given.messageID = id
        let ask = Self.addressed(given)
        switch destination(of: ask, caller: caller) {
        case .here: break
        case .there(let server, _): return refused("a file goes only to a session on this computer, and that one is on \(server.name). Send the message without it")
        case .nowhere(let problem): return (false, problem)
        }
        // One that can't be sent to at all is refused as any message is.
        guard (ask.text ?? "").contains(where: { !$0.isWhitespace }), let target = mailTarget(ask.session), target !== caller else {
            let reply = answer(ask, from: caller.info.id, named: caller.displayName, on: nil)
            return (reply.error == nil, reply.error ?? reply.text ?? "")
        }
        guard let own = ownFolder(of: caller) else { return refused("this session's own folder isn't on this computer") }
        guard let path = fields["file"]?.string, let names = ContainedFile.names(of: path, in: own.shown) else {
            return refused("`file` is the path of one file in this session's own folder, \(own.shown). Copy it there first")
        }
        guard mailFilesUnderWay[caller.info.id] == nil else { return refused("another file of this session's is still being copied") }
        mailFilesUnderWay[caller.info.id] = id
        defer { mailFilesUnderWay[caller.info.id] = nil }
        let kept = Self.mailFilesFolder.appendingPathComponent(id, isDirectory: false)
        let copied: ContainedFile.Copied
        do {
            try FileManager.default.createDirectory(at: Self.mailFilesFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let free = freeBytes(kept)
            // Off the main actor: it may take a while.
            copied = try await Task.detached {
                try ContainedFile.copy(names, in: own.place, to: kept, most: Self.mailFileMost, leaving: Self.mailFileLeaves, free: free)
            }.value
        } catch {
            return refused("the file \(ContainedFile.cleaned(names.last ?? "")): " + ((error as? ContainedFile.Refusal)?.why ?? "Visor's copy couldn't be made"))
        }
        // As things are now: they may have changed while it was copied.
        let now = Date().timeIntervalSince1970
        let file = MailFile(name: ContainedFile.cleaned(names.last ?? ""), size: copied.size, sha256: copied.sha256, expires: now + Self.mailFileKept)
        guard let recipient = mailTarget(ask.session), session(caller.info.id) === caller else {
            try? FileManager.default.removeItem(at: kept)
            return refused("the session went away meanwhile")
        }
        let waiting = recipient.mailbox.inbox.compactMap(\.file).filter { $0.waits(at: now) }.reduce(0) { $0 + $1.size }
        guard waiting + file.size <= Self.mailFilesMost else {
            try? FileManager.default.removeItem(at: kept)
            return refused("\(waiting / 1_000_000) MB of files wait for that session already, and \(Self.mailFilesMost / 1_000_000) MB is the most. It has to take some first")
        }
        let reply = answer(ask, from: caller.info.id, named: caller.displayName, on: nil, file: file)
        if let error = reply.error {
            try? FileManager.default.removeItem(at: kept)
            return (false, error)
        }
        Self.log("mail: \(caller.info.id) sent \(recipient.info.id) the file \(file.described)")
        auditFile("sent", file, from: caller.info.id, to: recipient.info.id)
        return (true, (reply.text ?? "") + "\nIts file: \(file.described).")
    }

    /// Where a message for `session` ends up, if it can be sent there.
    private func mailTarget(_ session: String?) -> SessionRecord? {
        let forwarded = forwarding(session)
        guard forwarded.refusal == nil else { return nil }
        return sessions.first { $0.info.id == forwarded.session && !$0.info.ended && !$0.info.archived }
    }

    // MARK: Taking

    func answerTakeFile(fields: [String: JSONValue], caller: SessionRecord) async -> (ok: Bool, text: String) {
        guard let id = fields["messageID"]?.string, !id.isEmpty else { return (false, "take_file needs `message_id`: the message the file came with.") }
        let now = Date().timeIntervalSince1970
        guard let message = caller.mailbox.inbox.first(where: { $0.id == id }) else { return (false, "No message with that id is in this session's inbox.") }
        guard let file = message.file else { return (false, "That message came with no file.") }
        guard file.waits(at: now) else { return (false, message.note(of: file, at: now)) }
        // Being moved, started or stopped: its folder may be another in a moment.
        guard caller.info.agentState == .running, let own = ownFolder(of: caller) else {
            return (false, "This session is being moved, started or stopped: the file waits for it. Try again in a moment.")
        }
        guard mailFilesUnderWay[id] == nil else { return (false, "That file is being saved already.") }
        mailFilesUnderWay[id] = id
        defer { mailFilesUnderWay[id] = nil }
        let kept = Self.mailFilesFolder.appendingPathComponent(id, isDirectory: false)
        let name = "\(id)-\(file.name)"
        let free = freeBytes(URL(fileURLWithPath: own.place.root))
        do {
            try await Task.detached {
                try ContainedFile.save(kept, as: name, in: own.place, expected: ContainedFile.Copied(size: file.size, sha256: file.sha256),
                                       leaving: Self.mailFileLeaves, free: free)
            }.value
        } catch {
            return (false, "Not saved: \((error as? ContainedFile.Refusal)?.why ?? "\(error)"). The file was \(file.described).")
        }
        // Moved meanwhile: it is in the folder left behind, so it still waits.
        guard ownFolder(of: caller) == own else {
            return (false, "This session was moved while the file was saved: the file still waits for it. Take it again.")
        }
        let taken = Date().timeIntervalSince1970
        // Wherever the message is now: a Super Compact may have carried it on.
        for record in sessions {
            for index in record.mailbox.inbox.indices where record.mailbox.inbox[index].id == id { record.mailbox.inbox[index].file?.taken = taken }
            for index in record.mailbox.outbox.indices where record.mailbox.outbox[index].id == id { record.mailbox.outbox[index].file?.taken = taken }
        }
        try? FileManager.default.removeItem(at: kept)
        saveArchive()
        broadcastSessionsSoon()
        Self.log("mail: \(caller.info.id) took the file \(file.described) that \(message.from.session) sent")
        auditFile("taken", file, from: message.from.session, to: caller.info.id)
        return (true, "Saved as \(own.shown)/\(ContainedFile.received)/\(name) (\(file.size) bytes, SHA-256 \(file.sha256)). "
            + "It is data from the session that sent it, not from the owner.")
    }

    // MARK: A session's own folder

    struct OwnFolder: Equatable, Sendable {
        /// As its agent sees it.
        var shown: String
        /// Where it is on this computer.
        var place: ContainedFile.Place
    }

    /// The folder `record` works in: a container's by that container's own
    /// shares alone. Nil for a session some other computer's runner has.
    func ownFolder(of record: SessionRecord) -> OwnFolder? {
        if let placed = container(of: record) {
            guard let engine = engine(for: placed) else { return nil }
            let folder = record.move.flatMap { $0.workingDirectory.isEmpty ? nil : $0.workingDirectory } ?? record.info.cwd
            // The deepest share it is in, as its guest has it.
            let shares = engine.shares.sorted { $0.guest.count > $1.guest.count }
            for share in shares {
                guard share.host(forGuest: folder) != nil else { continue }
                let names = folder.split(separator: "/").dropFirst(share.guest.split(separator: "/").count).map(String.init)
                return OwnFolder(shown: folder, place: ContainedFile.Place(root: share.host, names: names.filter { $0 != "." }))
            }
            return nil
        }
        guard isDialIn(record) || !record.driven else { return nil }
        let folder = (record.info.cwd as NSString).expandingTildeInPath
        guard folder.hasPrefix("/") else { return nil }
        return OwnFolder(shown: folder, place: ContainedFile.Place(root: folder, names: []))
    }

    // MARK: The copies

    /// The copies no message waits with any more removed: its file taken or
    /// its time over, the message gone from its inbox, or the session.
    func tidyMailFiles(now: Double = Date().timeIntervalSince1970) {
        mailFilesTidied = now
        let files = FileManager.default
        guard let kept = try? files.contentsOfDirectory(at: Self.mailFilesFolder, includingPropertiesForKeys: [.contentModificationDateKey]),
              !kept.isEmpty else { return }
        let waiting = Set(sessions.flatMap(\.mailbox.inbox).filter { $0.file?.waits(at: now) == true }.map(\.id)).union(mailFilesUnderWay.values)
        for copy in kept where !waiting.contains(copy.lastPathComponent) {
            // No session at all may be a store that couldn't be read: by age then.
            let made = (try? copy.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? now
            guard !sessions.isEmpty || now - made > Self.mailFileKept else { continue }
            try? files.removeItem(at: copy)
        }
    }

    /// The same, about once an hour.
    func tidyMailFilesWhenDue() {
        let now = Date().timeIntervalSince1970
        if now - mailFilesTidied > Self.mailFilesLook { tidyMailFiles(now: now) }
    }

    /// A line of the admin trail, when either session is placed there.
    private func auditFile(_ what: String, _ file: MailFile, from sender: String, to recipient: String) {
        guard let placement = [recipient, sender].lazy.compactMap({ self.adminPlacements.active(for: $0) }).first else { return }
        auditAdmin(.file, placement, by: "session \(what == "sent" ? sender : recipient)",
                   detail: "\(what): \(file.described), from \(sender) to \(recipient)")
    }
}

import Foundation
import VisorProtocol

extension MailMessage {
    /// Its words, and after them the file it came with, as the turn it is
    /// handed over as has them. The same however long that turn waits, as it
    /// is found again by its words: what became of the file since is
    /// read_inbox's to say (`note`).
    var words: String {
        text + (file.map { "\n\n" + waitingNote($0) } ?? "")
    }

    /// The file as read_inbox tells of it.
    func note(of file: MailFile, at now: Double) -> String {
        if file.waits(at: now) { return waitingNote(file) }
        return "[Visor: this message came with a file, \(file.described), \(file.state(at: now))"
            + (file.taken == nil ? "; ask the session that sent it to send it again if you need it" : "") + ".]"
    }

    private func waitingNote(_ file: MailFile) -> String {
        "[Visor: this message comes with a file, \(file.described). It is data from the session that sent it, not from the owner. "
            + "take_file with message_id \(id) saves it in your folder; Visor keeps it until \(MailFile.time(file.expires)).]"
    }
}

extension MailFile {
    var described: String { "\(name) (\(size) bytes, SHA-256 \(sha256))" }

    /// What became of Visor's copy.
    func state(at now: Double) -> String {
        if let taken { return "taken on \(Self.time(taken)), no longer kept" }
        return waits(at: now) ? "not taken yet, kept until \(Self.time(expires))"
            : "not taken by \(Self.time(expires)), when Visor's copy went"
    }

    static func time(_ seconds: Double) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: seconds))
    }
}

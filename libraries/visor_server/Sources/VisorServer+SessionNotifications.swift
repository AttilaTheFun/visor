// A session's notifications switched on or off (`notifications`): the
// session's own, kept with it in the sessions' store and told to every
// client, so each device shows the same switch. Off, nothing it does is pushed
// but the widget's silent state (VisorServer+Push), and clients make no
// notifications of their own for it.

import Foundation
import VisorProtocol

extension VisorServer {
    func performNotifications(_ envelope: Envelope) {
        guard let record = session(envelope.session), let on = envelope.on else { return }
        guard record.info.notifications != on else {
            broadcastSessions()
            return
        }
        record.info.notifications = on
        Self.log("\(record.info.title): notifications \(on ? "on" : "off")")
        saveArchive()
        broadcastSessions()
    }

    /// One kind of a session's notifications on or off (`text` the kind),
    /// for every device: its others, and its own switch, as they were.
    func performNotificationKind(_ envelope: Envelope) {
        guard let record = session(envelope.session), let on = envelope.on, let kind = envelope.text.flatMap(PushKind.init(rawValue:)) else {
            return
        }
        var off = record.info.notificationsOff ?? []
        guard off.contains(kind.rawValue) == on else {
            broadcastSessions()
            return
        }
        if on { off.removeAll { $0 == kind.rawValue } } else { off.append(kind.rawValue) }
        record.info.notificationsOff = PushKind.allCases.map(\.rawValue).filter(off.contains)
        Self.log("\(record.info.title): \(kind.title) notifications \(on ? "on" : "off")")
        saveArchive()
        broadcastSessions()
    }

    /// The agent's own notification for the person (Visor's MCP tool
    /// `notify`): kept on its session, so its server pushes it and clients
    /// that make their own notifications see a new one (`notification`'s
    /// id), unless the session has notifications, or this kind, off.
    func notify(_ envelope: Envelope, caller: SessionRecord) -> Envelope {
        var reply = Envelope(type: "agent_result")
        reply.id = envelope.id
        let text = (envelope.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            reply.error = "notify needs `text`: what to tell the person."
            return reply
        }
        guard caller.info.tells(.custom) else {
            reply.text = caller.info.notifications
                ? "Not sent: the person has switched this session's custom notifications off."
                : "Not sent: the person has switched this session's notifications off."
            return reply
        }
        // One a minute from a session, so an agent in a loop can't flood
        // the person's phone: refused, saying when to try again.
        let now = Date().timeIntervalSince1970
        if let last = caller.info.notification?.at, now - last < Self.notificationInterval {
            let wait = Int((Self.notificationInterval - (now - last)).rounded(.up))
            reply.text = "Not sent: one notification a minute; try again in \(max(1, wait)) s."
            return reply
        }
        let words = String(text.prefix(Self.notificationLimit))
        caller.info.notification = SessionNotification(id: UUID().uuidString.lowercased(), text: words, at: now)
        Self.log("\(caller.info.title): notification asked for by its agent")
        saveArchive()
        broadcastSessions()
        reply.text = sendsPushes || !connections.isEmpty
            ? "Sent to the person's devices."
            : "Kept: no device has asked for notifications from this computer yet."
        return reply
    }

    /// The most of an agent's notification that is told, in characters.
    static let notificationLimit = 1000
    /// The least time between two of a session's notifications, in seconds.
    static let notificationInterval: Double = 60
}

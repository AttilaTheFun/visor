// `wake_me` and `wake_ups`, Visor's MCP tools for an agent to be woken
// (WakeUp): set one (in some seconds, or at a time; once, or every so
// often, a number of times or until it's cancelled), cancel one by its id, list what's pending. The
// server looks every few seconds; what's due goes to its session as one
// turn of its own (TurnOrigin.system), joined with whatever else waits, and
// after any turn under way: deliver queues it, and nothing is interrupted.
// Kept with the session across a restart (StoredSession.wakeUps), and
// dropped when it's archived.

import Foundation
import VisorProtocol

extension VisorServer {
    /// How often the server looks for wake-ups that are due.
    nonisolated static let wakeUpLook: Duration = .seconds(5)

    /// `wake_me`: its arguments are the ask's `text`, as JSON (the MCP
    /// bridge passes them on as given).
    func wakeMe(_ envelope: Envelope, caller: SessionRecord, now: Date = Date()) -> Envelope {
        var reply = Envelope(type: "agent_result")
        reply.id = envelope.id
        let asked = parseJSON(envelope.text ?? "") ?? .object([:])
        func number(_ key: String) -> Double? { asked[key].double ?? asked[key].string.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
        // Cancelled: by its id.
        if let cancel = asked["cancel"].string?.trimmingCharacters(in: .whitespaces), !cancel.isEmpty {
            guard caller.wakeUps.contains(where: { $0.id == cancel }) else {
                reply.error = "No wake-up \(cancel) is pending for this session (wake_ups lists them)."
                return reply
            }
            caller.wakeUps.removeAll { $0.id == cancel }
            saveArchive()
            reply.text = "Cancelled \(cancel)."
            return reply
        }
        let text = (asked["text"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            reply.error = "wake_me needs `text`: what to be told when it's due (and `in_seconds` or `at`)."
            return reply
        }
        var due: Date?
        if let seconds = number("in_seconds") { due = now.addingTimeInterval(seconds) }
        if let at = asked["at"].string, let when = Self.wakeDate(at) { due = when }
        guard let due else {
            reply.error = "wake_me needs `in_seconds` (a number of seconds from now) or `at` (a time, ISO 8601 with its zone)."
            return reply
        }
        let after = due.timeIntervalSince(now)
        guard after >= WakeUp.soonest, after <= WakeUp.latest else {
            reply.error = "A wake-up is due between \(Int(WakeUp.soonest)) s and 7 days from now; this one is \(Int(after)) s away."
            return reply
        }
        var wakeUp = WakeUp(id: WakeUp.newID(), text: String(text.prefix(2000)), due: due)
        let endless = asked["until_cancelled"].bool ?? (asked["until_cancelled"].string == "true")
        guard !endless || (number("every_seconds") != nil && number("count") == nil) else {
            reply.error = "until_cancelled goes with every_seconds, and without count."
            return reply
        }
        if let every = number("every_seconds") {
            guard every >= WakeUp.minimumEvery else {
                reply.error = "A repeating wake-up is at least \(Int(WakeUp.minimumEvery)) s apart (every_seconds)."
                return reply
            }
            let times = number("count").map { Int($0) } ?? WakeUp.defaultTimes
            guard (1...WakeUp.mostTimes).contains(times) else {
                reply.error = "A repeating wake-up goes over 1 to \(WakeUp.mostTimes) times (count)."
                return reply
            }
            wakeUp.every = every
            wakeUp.remaining = endless ? nil : times
        }
        guard caller.wakeUps.count < WakeUp.mostPending else {
            reply.error = "This session has \(WakeUp.mostPending) wake-ups pending already: cancel one first (wake_ups lists them)."
            return reply
        }
        caller.wakeUps.append(wakeUp)
        saveArchive()
        Self.log("\(caller.info.title): wake-up \(wakeUp.id) set, due in \(Int(after)) s")
        reply.text = "Set: \(wakeUp.line(now: now)). Its id, \(wakeUp.id), cancels it (wake_me with `cancel`). End your turn now: "
            + "it goes over as a turn of its own when it's due, after any turn under way, with whatever else waits."
        return reply
    }

    /// `wake_ups`: the session's pending wake-ups, soonest first.
    func listWakeUps(_ envelope: Envelope, caller: SessionRecord, now: Date = Date()) -> Envelope {
        var reply = Envelope(type: "agent_result")
        reply.id = envelope.id
        let pending = caller.wakeUps.sorted { $0.due < $1.due }
        reply.text = pending.isEmpty ? "No wake-ups pending." : pending.map { $0.line(now: now) }.joined(separator: "\n")
        return reply
    }

    /// A time as `at` gives it: ISO 8601, with fractions or not.
    nonisolated static func wakeDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        let fractions = ISO8601DateFormatter()
        fractions.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return plain.date(from: trimmed) ?? fractions.date(from: trimmed)
    }

    /// The wake-ups due at `now`, each session's as one turn; a repeating
    /// one's next set (from now, so a server that was down gives one turn,
    /// not each it missed), and those done dropped. One that repeats until
    /// it's cancelled isn't told again while its last turn still waits (the
    /// session's container is off, say): there'd be no end to them.
    func wakeDueSessions(now: Date = Date()) {
        var changed = false
        for record in sessions where !record.wakeUps.isEmpty {
            if record.info.archived {
                record.wakeUps = []
                changed = true
                continue
            }
            let past = record.wakeUps.filter { $0.due <= now }
            guard !past.isEmpty else { continue }
            let due = past.filter { wakeUp in !(wakeUp.endless && record.info.queued.contains { wakeUp.isTold(in: $0) }) }
            changed = true
            var kept: [WakeUp] = []
            for var wakeUp in record.wakeUps {
                guard wakeUp.due <= now else { kept.append(wakeUp); continue }
                if let every = wakeUp.every, wakeUp.endless || (wakeUp.remaining ?? 0) > 1 {
                    wakeUp.remaining = wakeUp.remaining.map { $0 - 1 }
                    wakeUp.due = now.addingTimeInterval(every)
                    kept.append(wakeUp)
                }
            }
            record.wakeUps = kept
            guard !due.isEmpty else { continue }
            Self.log("\(record.info.title): \(due.count) wake-up(s) due: \(due.map(\.id).joined(separator: ", "))")
            deliver(WakeUp.turn(due), to: record, origin: .system)
        }
        if changed { saveArchive() }
    }

    /// Wake-ups looked for every few seconds while the server runs.
    func keepWaking() {
        wakeUpTimer?.cancel()
        wakeUpTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.wakeUpLook)
                self?.wakeDueSessions()
                self?.measureBoxesWhenDue()
                self?.tidyMailFilesWhenDue()
            }
        }
    }
}

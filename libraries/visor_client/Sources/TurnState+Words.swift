// Where a turn stands, in the words the chat's line under the thread and
// the sessions list's line under a session say it: "Sending…",
// "Thinking…", "Compacting…", "Responding…", "Running Bash: bazel test …", "Waiting for
// 2 subagents", "Waiting for approval". Nothing for an idle one.

import Foundation
import VisorProtocol

extension TurnState {
    /// The turn's line; nil when it is idle.
    public var words: String? {
        switch phase {
        case .idle: nil
        case .sending: "Sending…"
        case .thinking: compacting == nil ? "Thinking…" : "Compacting…"
        case .responding: "Responding…"
        case .waiting: Self.words(waitingOn: waits)
        }
    }

    /// The thread's line at `now`: `words`, and while the agent compacts,
    /// for how long and, where it is so (`startsOver`: Claude Code throws
    /// the summary away), that stopping it makes it begin again; and once
    /// the agent has long written nothing, for how long.
    public func words(at now: Date, startsOver: Bool) -> String? {
        guard let words else { return nil }
        if let quiet { return words + " (quiet for \(Self.minutes(now.timeIntervalSince1970 - quiet)))" }
        guard let compacting else { return words }
        let time = Self.elapsed(now.timeIntervalSince1970 - compacting).map { " " + $0 } ?? ""
        return words + time + (startsOver ? " (stopping starts it over)" : "")
    }

    /// "40 s", "1 min 20 s", in steps of ten seconds; nil before the first
    /// (or where this device's clock is behind the computer's).
    static func elapsed(_ seconds: Double) -> String? {
        let whole = Int(max(0, min(seconds, 86_400))) / 10 * 10
        if whole == 0 { return nil }
        let (minutes, rest) = (whole / 60, whole % 60)
        if minutes == 0 { return "\(rest) s" }
        return "\(minutes) min" + (rest > 0 ? " \(rest) s" : "")
    }

    /// "4 min", "1 h 5 min", in whole minutes; at least the three it takes
    /// to be said at all (where this device's clock is behind).
    static func minutes(_ seconds: Double) -> String {
        let whole = Int(max(180, min(seconds, 31_536_000))) / 60
        let (hours, rest) = (whole / 60, whole % 60)
        if hours == 0 { return "\(rest) min" }
        return "\(hours) h" + (rest > 0 ? " \(rest) min" : "")
    }

    /// Since when what the thread's line says a time for goes on; nil when it
    /// says none.
    public var timed: Double? { compacting ?? quiet }

    /// What sort of work the line is about (a shell, a monitor, a
    /// subagent, another tool), for its symbol; nil for anything else.
    public var work: StatusItem.Kind? { phase == .waiting ? waits.first?.work : nil }

    /// What a waiting turn waits on, the first of it by name: what the
    /// person has to answer first, then subagents counted, then a tool
    /// call or background work by its line, with how many more.
    static func words(waitingOn waits: [TurnWait]) -> String {
        guard let first = waits.first else { return "Waiting…" }
        switch first.kind {
        case .approval: return "Waiting for approval"
        case .question: return "Waiting for your answer"
        case .signIn: return "Waiting for sign-in"
        case .tool, .subagent, .background: break
        }
        let more = waits.count - 1
        if waits.allSatisfy({ $0.kind == .subagent }) {
            if more > 0 { return "Waiting for \(waits.count) subagents" }
            return first.label.isEmpty ? "Waiting for a subagent" : "Waiting for a subagent: \(first.label)"
        }
        let rest = more > 0 ? " and \(more) more" : ""
        switch first.kind {
        case .tool: return "Running \(first.label)\(rest)"
        case .subagent: return "Waiting for a subagent: \(first.label)\(rest)"
        default: return "Waiting on \(first.label)\(rest)"
        }
    }
}

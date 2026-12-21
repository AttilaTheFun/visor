// A session's turn states as its clients are told them: each change at
// once, but a tool call's state, once told, held for at least `held`
// before a state without that call is told, so that a call that ends at
// once (a Read, a quick command, a short MCP call) is still seen for a
// beat, whichever path its agent runs on. What changes meanwhile waits,
// the latest of it told once the hold is over, but a state that shows a
// call not yet told is never passed over: every call is told. What the
// person has to answer (an approval, a question, a sign-in) is told at
// once, passing over whatever waits.

import VisorProtocol

package struct TurnPacer {
    /// How long a tool call's state is shown at least.
    package static let toolHeld: Duration = .milliseconds(500)

    /// The state last told.
    package private(set) var told = TurnState.idle
    /// The calls the told state shows, each since it was first told.
    private var shownSince: [String: ContinuousClock.Instant] = [:]
    /// Every call told this turn.
    private var seen: Set<String> = []
    /// What waits for a hold to end, in order.
    private var waiting: [TurnState] = []

    package init() {}

    /// The turn is `state` now: the states to tell now, in order (none
    /// while a hold keeps them waiting; `flush` tells them).
    package mutating func offer(_ state: TurnState, at now: ContinuousClock.Instant, held: Duration) -> [TurnState] {
        guard state != (waiting.last ?? told) else { return [] }
        if Self.asks(state) {
            waiting = []
            return [tell(state, at: now)]
        }
        // What waits is overtaken by this, unless it shows a call not yet
        // told that this doesn't.
        let calls = Self.calls(state)
        while let last = waiting.last, Self.calls(last).subtracting(seen).isSubset(of: calls) { waiting.removeLast() }
        if waiting.isEmpty, state == told { return [] }
        waiting.append(state)
        return flush(at: now, held: held)
    }

    /// What waited and may be told now, in order.
    package mutating func flush(at now: ContinuousClock.Instant, held: Duration) -> [TurnState] {
        var said: [TurnState] = []
        while let next = waiting.first, releases(next, at: now, held: held) {
            waiting.removeFirst()
            said.append(tell(next, at: now))
        }
        return said
    }

    /// When the first state waiting may be told; nil when none waits.
    package func nextRelease(held: Duration) -> ContinuousClock.Instant? {
        guard let next = waiting.first else { return nil }
        let staying = Self.calls(next)
        return shownSince.filter { !staying.contains($0.key) }.values.max().map { $0 + held }
    }

    /// Whether every call the told state shows that `next` doesn't has
    /// been shown for `held`.
    private func releases(_ next: TurnState, at now: ContinuousClock.Instant, held: Duration) -> Bool {
        let staying = Self.calls(next)
        return shownSince.allSatisfy { id, since in staying.contains(id) || now - since >= held }
    }

    private mutating func tell(_ state: TurnState, at now: ContinuousClock.Instant) -> TurnState {
        let calls = Self.calls(state)
        for id in calls where shownSince[id] == nil { shownSince[id] = now }
        shownSince = shownSince.filter { calls.contains($0.key) }
        seen.formUnion(calls)
        if state.isIdle { seen = [] }
        told = state
        return state
    }

    /// The tool calls and subagents a state shows running, by id.
    static func calls(_ state: TurnState) -> Set<String> {
        guard state.phase == .waiting else { return [] }
        return Set(state.waits.filter { $0.kind == .tool || $0.kind == .subagent }.map(\.id))
    }

    /// Whether the state waits on the person.
    static func asks(_ state: TurnState) -> Bool {
        state.phase == .waiting && state.waits.contains { $0.kind == .approval || $0.kind == .question || $0.kind == .signIn }
    }
}

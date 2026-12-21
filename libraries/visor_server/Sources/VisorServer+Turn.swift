// A session's turn state (TurnState: sending, thinking, responding, waiting
// on something, idle), told whenever it changes: to the session's
// subscribers as `turn`, to those polling with the state, and to every
// client with the sessions list (`SessionInfo.turn`), for the line under a
// session at work. It changes a few times a turn, not with every piece of
// the reply: streamed words move it to `responding` once. A tool call's
// state is held for at least `toolHeld` once told (TurnPacer), so a call
// that ends at once is still seen, on the host path and under a wrapper
// alike.

import VisorProtocol

extension VisorServer {
    /// Tells the session's turn state if it changed since it was last told
    /// (or once a tool call's hold is over); the list, a moment later,
    /// unless it is being sent now (`listed`).
    func tellTurn(_ record: SessionRecord, listed: Bool = false) {
        for state in record.turnPacer.offer(record.currentTurn, at: .now, held: toolHeld) { told(state, of: record, listed: listed) }
        paceTurn(record)
    }

    private func told(_ state: TurnState, of record: SessionRecord, listed: Bool) {
        record.toldTurn = state
        record.info.turn = state.isIdle ? nil : state
        broadcast(.turn(session: record.info.id, state), session: record)
        if !listed { broadcastSessionsSoon() }
    }

    /// What waits for a tool call's hold, told when it is over.
    private func paceTurn(_ record: SessionRecord) {
        record.turnPacing?.cancel()
        record.turnPacing = nil
        guard let release = record.turnPacer.nextRelease(held: toolHeld) else { return }
        record.turnPacing = Task { @MainActor [weak self, weak record] in
            try? await Task.sleep(until: release, clock: .continuous)
            guard !Task.isCancelled, let self, let record else { return }
            record.turnPacing = nil
            for state in record.turnPacer.flush(at: .now, held: self.toolHeld) { self.told(state, of: record, listed: false) }
            self.paceTurn(record)
        }
    }
}

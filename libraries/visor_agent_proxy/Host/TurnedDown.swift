// A credential its service turned down (401) isn't sent again at every
// request: a revoked one sent on and on could have the service limit the
// owner's account. It rests a minute, doubled each time it's turned down
// again, an hour at most; then one request asks whether it's good again.

import Foundation

struct TurnedDown {
    /// How often in a row it was turned down.
    private var refusals = 0
    /// Not sent before this, once turned down.
    private var retry = Date.distantPast
    /// Whether one request was let through since, to ask again.
    private var asking = false

    var isDown: Bool { refusals > 0 }

    static func pause(after refusals: Int) -> TimeInterval { min(60 * Double(1 << min(max(refusals, 1) - 1, 6)), 3600) }

    /// Whether a request may go with it now. Once it's down, the one that
    /// may asks for all; the others wait for its answer.
    mutating func maySend(_ now: Date) -> Bool {
        guard isDown else { return true }
        guard now >= retry else { return false }
        asking = true
        retry = now.addingTimeInterval(Self.pause(after: 1))
        return true
    }

    mutating func taken() {
        refusals = 0
        asking = false
    }

    mutating func refused(_ now: Date) {
        // Requests sent together count once.
        guard !isDown || asking else { return }
        asking = false
        refusals += 1
        retry = now.addingTimeInterval(Self.pause(after: refusals))
    }
}

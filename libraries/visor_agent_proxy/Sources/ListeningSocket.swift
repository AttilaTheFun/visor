// A listening socket and the one thread that accepts on it.

import CAgentProxyPOSIX
import Foundation

/// Its descriptor's number is the accept thread's to close, never `stop()`'s:
/// closed there, the number could be another listener's by the time the
/// thread calls accept on it again, and that one's connections would be
/// taken here, by what has been stopped.
final class ListeningSocket: Sendable {
    private enum Phase { case idle, accepting, stopped }

    private let descriptor: Int32
    private let phase = Locked(Phase.idle)

    /// `descriptor`: a listening socket, this one's from here on.
    init(_ descriptor: Int32) { self.descriptor = descriptor }

    /// Each connection given to `take`, on the accept thread, until `stop()`.
    /// Once only.
    func start(_ take: @escaping @Sendable (Int32) -> Void) {
        let starts = phase.withLock { phase -> Bool in
            guard phase == .idle else { return false }
            phase = .accepting
            return true
        }
        guard starts else { return }
        Thread.detachNewThread { [self] in
            // Not while `stop()` is at it: the number, free by then, could be
            // another's that it would put nothing in the place of.
            defer {
                phase.withLock { phase in
                    phase = .stopped
                    close(descriptor)
                }
            }
            while true {
                let connection = agent_proxy_accept(descriptor)
                if connection < 0 { return }
                take(connection)
            }
        }
    }

    /// Listens no more: its port is free at once, and the accept thread ends.
    func stop() {
        phase.withLock { phase in
            switch phase {
            case .idle: close(descriptor)
            case .accepting: agent_proxy_stop_listening(descriptor)
            case .stopped: break
            }
            phase = .stopped
        }
    }
}

// A listening socket and the one thread that accepts on it.

import CAgentProxyPOSIX
import Foundation

/// Its descriptor is the accept thread's to close, never `stop()`'s: closed
/// there, its number could be another listener's by the time the thread
/// accepts on it again, and that one's connections would be taken here, by
/// what has been stopped. `stop()` wakes the thread and waits for it to have.
final class ListeningSocket: Sendable {
    private enum Phase { case idle, accepting(ObjectIdentifier?), stopped }

    private let descriptor: Int32
    /// Two joined sockets: the thread waits on `woken`, `stop()` closes `wake`.
    private let woken: Int32, wake: Int32
    private let phase = Locked(Phase.idle)
    private let closed = DispatchSemaphore(value: 0)

    /// `descriptor`: a listening socket, this one's from here on. Nil, and
    /// closed, when there are no descriptors left for the pair.
    init?(_ descriptor: Int32) {
        var pair: [Int32] = [-1, -1]
        guard agent_proxy_joined_sockets(&pair) == 0 else {
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        (woken, wake) = (pair[0], pair[1])
    }

    /// Each connection given to `take`, on the accept thread, until `stop()`.
    /// Once only.
    func start(_ take: @escaping @Sendable (Int32) -> Void) {
        let starts = phase.withLock { phase -> Bool in
            guard case .idle = phase else { return false }
            phase = .accepting(nil)
            return true
        }
        guard starts else { return }
        Thread.detachNewThread { [self] in
            let this = ObjectIdentifier(Thread.current)
            phase.withLock { if case .accepting = $0 { $0 = .accepting(this) } }
            while true {
                let connection = agent_proxy_accept_until(descriptor, woken)
                if connection < 0 { break }
                take(connection)
            }
            close(descriptor)
            close(woken)
            phase.withLock { phase in
                // Ended by itself, its listener gone: nobody is left to wake it.
                if case .accepting = phase { close(wake) }
                phase = .stopped
            }
            closed.signal()
        }
    }

    /// Listens no more. Its port is free on return, unless it's `take` that
    /// calls this: then as soon as that has returned.
    func stop() {
        let waits = phase.withLock { phase -> Bool in
            defer { phase = .stopped }
            switch phase {
            case .idle:
                close(descriptor)
                close(woken)
                close(wake)
                return false
            case .accepting(let thread):
                close(wake)
                return thread != ObjectIdentifier(Thread.current)
            case .stopped:
                return false
            }
        }
        if waits { _ = closed.wait(timeout: .now() + 5) }
    }
}

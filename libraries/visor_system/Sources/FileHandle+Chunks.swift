import Foundation

extension FileHandle {
    /// What the other end of a pipe writes, as it writes it; the stream
    /// ends when that end closes. Read on a thread of its own, blocking: a
    /// dispatch source on the descriptor (`readabilityHandler`) went
    /// unheard on Linux once an earlier one, on a descriptor closed under
    /// it, had held the same number, and its reader waited for an end that
    /// had come. The handle is closed at that end: on Linux the thread's
    /// block isn't let go of once it has run, so each command a server ran
    /// left a descriptor open for as long as it lived.
    package var chunks: AsyncStream<Data> {
        AsyncStream { continuation in
            let thread = Thread { [self] in
                while true {
                    let data = availableData
                    if data.isEmpty { break }
                    continuation.yield(data)
                }
                try? close()
                continuation.finish()
            }
            thread.start()
        }
    }
}

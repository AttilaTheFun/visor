// What the microphone has heard since the start: appended on the audio
// thread, taken on the main actor.

import Synchronization

final class HeardSamples: Sendable {
    private let samples = Mutex<[Float]>([])

    func append(_ more: [Float]) { samples.withLock { $0 += more } }

    func take() -> [Float] {
        samples.withLock { taken in
            defer { taken = [] }
            return taken
        }
    }

    func clear() { samples.withLock { $0 = [] } }
}

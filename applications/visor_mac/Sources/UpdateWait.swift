import Foundation
import Observation
import VisorUpdateInstall

/// An update waiting for sessions (VisorUpdates), for the menu bar and
/// Settings, which can call it off. Nil while nothing waits.
@MainActor
@Observable
final class UpdateWait {
    static let shared = UpdateWait()

    private(set) var current: UpdateWaiting?
    @ObservationIgnored private var pause: Task<Void, Never>?
    /// Whether the person said not to install it now.
    @ObservationIgnored private(set) var calledOff = false

    /// `waiting` shown for `duration`, or until it's called off.
    func wait(_ waiting: UpdateWaiting, for duration: Duration) async {
        current = waiting
        let pause = Task { _ = try? await Task.sleep(for: duration) }
        self.pause = pause
        await pause.value
    }

    func callOff() {
        guard current != nil else { return }
        calledOff = true
        pause?.cancel()
    }

    /// The wait is over: whether the update goes ahead.
    func done() -> Bool {
        defer { (current, calledOff) = (nil, false) }
        return !calledOff
    }

    var said: String? { current?.words { $0.formatted(date: .omitted, time: .shortened) } }
}

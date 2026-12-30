/// The lines on stdin, in the order they came: those passed over while a
/// turn waited for an interrupt (Replay.untilInterrupted) first.
final class Inbox {
    private var kept: [String] = []

    /// The next line, or nil at the end of stdin.
    func next() -> String? { kept.isEmpty ? readLine(strippingNewline: true) : kept.removeFirst() }

    /// Reads until a line `is` it, which is taken; the others are kept for
    /// `next`.
    func wait(for isIt: (String) -> Bool) {
        while let line = readLine(strippingNewline: true) {
            if isIt(line) { return }
            kept.append(line)
        }
    }
}

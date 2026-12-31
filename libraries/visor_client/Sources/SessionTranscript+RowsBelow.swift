import VisorProtocol

// The rows far below the reader aren't given to the thread: it is drawn up to
// `lastShown`, and goes on a page at a time as the reader comes down, or to
// its end at once. They stay held here, so what syncs and what the cache is
// written from are the same as ever; it's the thread's list that stays short.
extension SessionTranscript {
    /// The rows the thread draws: up to the last shown, or all of them.
    public var shownEntries: [TranscriptEntry] {
        let all = entries
        guard let end = shownEnd(all) else { return all }
        return Array(all[..<end])
    }

    /// Whether rows held come after those the thread draws.
    public var endsShort: Bool { shownEnd(entries) != nil }

    /// How many messages (not tool calls) have come in at the thread's end
    /// since rows were last kept from it or given back.
    public var newBelow: Int {
        let all = entries
        guard let end = shownEnd(all) else { return 0 }
        return max(0, Self.messages(all[end...]) - belowAtLast)
    }

    /// The index after the last row shown; nil when they go to the end.
    private func shownEnd(_ all: [TranscriptEntry]) -> Int? {
        guard let lastShown, let index = all.lastIndex(where: { $0.id == lastShown }), index + 1 < all.count else { return nil }
        return index + 1
    }

    private static func messages(_ rows: ArraySlice<TranscriptEntry>) -> Int { rows.count { !$0.isToolCall } }

    /// The rows more than `keeping` below the one on screen at the bottom
    /// (`bottom`, by the id the thread shows it under) kept from it, `atLeast`
    /// at once. How many.
    @discardableResult
    func keepBack(below bottom: String, keeping: Int, atLeast: Int = 1) -> Int {
        let all = entries, end = shownEnd(all) ?? all.count
        guard let index = all[..<end].lastIndex(where: { displayID(of: $0) == bottom }), end - (index + 1 + keeping) >= max(1, atLeast) else { return 0 }
        show(all, upTo: index + 1 + keeping)
        return end - (index + 1 + keeping)
    }

    /// The next `count` rows given to the thread; more while they are nothing
    /// but tool calls, which are one short row however many.
    func showLater(_ count: Int, atMost: Int) {
        let all = entries
        guard let start = shownEnd(all) else { return }
        var end = min(all.count, start + count)
        while end < all.count, end - start < atMost, all[start..<end].allSatisfy(\.isToolCall) { end = min(all.count, end + count) }
        show(all, upTo: end)
    }

    /// All of them.
    func showEnd() {
        guard lastShown != nil else { return }
        lastShown = nil
    }

    private func show(_ all: [TranscriptEntry], upTo end: Int) {
        belowAtLast = Self.messages(all[end...])
        lastShown = end < all.count ? all[end - 1].id : nil
    }
}

import Foundation
import MessageCache
import VisorProtocol

// The rows before the first shown, a page at a time: from this device's
// cache while it has them, from the server past that. Reading, decoding
// and writing them happen off the main actor; the main actor only puts a
// page in front of the rows, and the thread's bottom anchor keeps what is
// on screen where it is.
extension AgentServerConnection {
    /// Asks for the rows before the first one the transcript has. Asked
    /// again while a page is on its way, it does nothing. A page of nothing
    /// but tool calls is one short row in the thread, however long: the
    /// page before it is read at once, until there is a message to show,
    /// and they go in together (a page at a time, each waiting to be asked
    /// for by the row above it, 3,000 calls took half a minute). A server
    /// slow to answer, or away, holds back nothing read already.
    public func loadEarlier(_ sessionID: String) {
        let transcript = transcript(for: sessionID)
        guard !transcript.loadingEarlier, !transcript.released, let first = transcript.entries.first?.id else { return }
        transcript.loadingEarlier = true
        transcript.gathered = []
        transcript.gatheringSince = .now
        readEarlier(sessionID, transcript, inFrontOf: first)
    }

    /// A page from the cache, before the rows gathered (or `first`, the
    /// thread's first); past the cache's, the server's.
    private func readEarlier(_ sessionID: String, _ transcript: SessionTranscript, inFrontOf first: String) {
        let before = transcript.gathered.first?.id ?? first
        let cache = cache, key = cacheKey(sessionID), limit = Self.cachePageRows
        Task { [weak self] in
            let page = await Self.cacheQueue.read { () -> (messages: [TranscriptEntry], more: Bool)? in
                guard let cache, let seq = cache.seq(of: before, in: key) else { return nil }
                return cache.messages(in: key, limit: limit, before: seq)
            }
            // The thread was replaced while the cache was read.
            guard let self, transcript.entries.first?.id == first else {
                transcript.loadingEarlier = false
                return
            }
            // Whether the server has rows before the cache's first is
            // not known here: until it has said it has none, assume so.
            let more = page?.more == true || !transcript.reachedStart
            if let page, !page.messages.isEmpty {
                transcript.gathered = page.messages + transcript.gathered
                if page.more, self.goesOn(page.messages, transcript) {
                    self.readEarlier(sessionID, transcript, inFrontOf: first)
                } else {
                    self.putGathered(sessionID, transcript, more: more)
                }
            } else {
                // Past what this device has: the server's.
                transcript.earlierAsked = before
                self.server.loadEarlier(sessionID, before: before)
            }
        }
    }

    /// Whether the page before `page` is read with it: nothing in it but
    /// tool calls, and not yet as much, or as long, as goes in at once.
    private func goesOn(_ page: [TranscriptEntry], _ transcript: SessionTranscript) -> Bool {
        transcript.gathered.count < Self.gatheredRows && ContinuousClock.now - transcript.gatheringSince < Self.gatheredFor
            && page.allSatisfy(\.isToolCall)
    }

    /// The server's page before `first`, asked for with rows gathered: not
    /// answered soon (a slow server, or one that has gone), those go in
    /// now, and the page after them when it comes. One asked for as the
    /// channel dropped is asked for again once it's back (askEarlierAgain).
    private func gatherOn(_ sessionID: String, _ transcript: SessionTranscript, before first: String) {
        transcript.earlierAsked = first
        server.loadEarlier(sessionID, before: first)
        Task { [weak self] in
            try? await Task.sleep(for: Self.gatheredWait)
            guard let self, transcript.earlierAsked == first, transcript.gathered.first?.id == first else { return }
            self.putGathered(sessionID, transcript, more: true)
            transcript.loadingEarlier = true
        }
    }

    /// The rows gathered put in front of the thread's, in one change. How many were new.
    @discardableResult
    private func putGathered(_ sessionID: String, _ transcript: SessionTranscript, more: Bool) -> Int {
        let added = transcript.putEarlier(transcript.gathered, more: more)
        transcript.gathered = []
        note("thread \(sessionID.prefix(8)): \(added) earlier rows put in above")
        return added
    }

    /// The server's rows before the one asked about: all of them kept on
    /// this device (where the server lets it), the last page of them
    /// shown, the rest read from the cache when the thread reaches them.
    func takeEarlier(_ envelope: Envelope, for sessionID: String) {
        guard let transcript = transcripts[sessionID], let before = transcript.earlierAsked else { return }
        transcript.earlierAsked = nil
        // The thread was replaced while the page was on its way.
        guard (transcript.gathered.first ?? transcript.entries.first)?.id == before else {
            transcript.gathered = []
            transcript.loadingEarlier = false
            return
        }
        if (envelope.entries ?? []).isEmpty, envelope.more == nil {
            return askBeforeTheNext(sessionID, transcript, before: before)
        }
        let rows = withoutCopies(envelope.entries ?? [], transcript, before: before)
        transcript.earlierInstead = nil
        let more = envelope.more ?? false
        if !rows.isEmpty, let cache {
            let key = cacheKey(sessionID)
            Self.cacheQueue.write {
                // Only in front of the row asked about, and only when it is
                // the first kept: anywhere else would leave a gap.
                guard let seq = cache.seq(of: before, in: key),
                      cache.messages(in: key, limit: 1, before: seq).messages.isEmpty else { return }
                try? cache.prepend(key, rows)
            }
        }
        // A server's page; an older one's may be larger.
        let page = Array(rows.suffix(Self.pageRows))
        let held = Set(transcript.gathered.map(\.id)).union(transcript.entries.map(\.id))
        let new = page.contains { !held.contains($0.id) }
        transcript.gathered = page + transcript.gathered
        // The next page of a run of calls, from the server too.
        if more, new, rows.count == page.count, let first = page.first?.id, goesOn(page, transcript) {
            return gatherOn(sessionID, transcript, before: first)
        }
        putGathered(sessionID, transcript, more: more || rows.count > page.count)
        // Nothing new (a server before 0.19 answers a row past its own
        // with rows the thread has): asking again would bring the same, so
        // the thread goes no further back rather than spin for ever.
        if !more { transcript.reachedStart = true }
        if !rows.isEmpty, !new {
            transcript.reachedStart = true
            transcript.hasEarlier = false
        }
    }

    /// The server doesn't know the row it was asked about (a message, by
    /// the id it had when it was sent): asked about the next one it may
    /// know, one an agent wrote. None, and the thread goes no further back
    /// for now: it may once the session moves on, or is opened again. A
    /// server before 0.108.1 says there is nothing before such a row.
    private func askBeforeTheNext(_ sessionID: String, _ transcript: SessionTranscript, before: String) {
        let held = transcript.gathered + transcript.entries
        let asked = transcript.earlierInstead ?? before
        if let index = held.firstIndex(where: { $0.id == asked }), index < Self.askedInstead,
           let next = held[(index + 1)...].first(where: { $0.role != .user }) {
            transcript.earlierAsked = before
            transcript.earlierInstead = next.id
            server.loadEarlier(sessionID, before: next.id)
            return
        }
        transcript.earlierInstead = nil
        note("thread \(sessionID.prefix(8)): the server can't place its first row, so no earlier rows for now")
        putGathered(sessionID, transcript, more: false)
    }

    /// The server's `rows`, before the row asked about in `before`'s place,
    /// without its copies, by other ids, of the rows held from `before` on.
    private func withoutCopies(_ rows: [TranscriptEntry], _ transcript: SessionTranscript, before: String) -> [TranscriptEntry] {
        let held = transcript.gathered + transcript.entries
        guard let instead = transcript.earlierInstead, let start = held.firstIndex(where: { $0.id == before }),
              let end = held.firstIndex(where: { $0.id == instead }), start < end else { return rows }
        func words(_ row: TranscriptEntry) -> String { row.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var kept = rows
        for row in held[start..<end].reversed() {
            if let last = kept.last, last.role == row.role, words(last) == words(row) || words(last).hasPrefix(words(row) + "\n\nAttached ") {
                kept.removeLast()
            }
        }
        return kept
    }

    /// After the channel comes back: asks again for any page that was on
    /// its way when it dropped.
    func askEarlierAgain() {
        for (id, transcript) in transcripts {
            if let before = transcript.earlierInstead ?? transcript.earlierAsked { server.loadEarlier(id, before: before) }
        }
    }
}

extension AgentServerConnection {
    /// Where the reader is in a session's thread, once they stop scrolling:
    /// `top` and `bottom`, the first and last rows on screen (by the ids the
    /// thread shows them under). Rows more than four pages above it are let go of, a page or
    /// more at a time; the cache has them (or the server, one that keeps
    /// them off this device's disk), and they come back a page at a time if
    /// the reader does. Those as far below `bottom` are kept from the thread
    /// (`keepBack`) until the reader comes down to them.
    public func reading(_ sessionID: String, top: String?, bottom: String? = nil) {
        guard let transcript = transcripts[sessionID] else { return }
        if let bottom {
            let back = transcript.keepBack(below: bottom, keeping: Self.keptBelowScreen, atLeast: Self.pageRows)
            if back > 0 { note("thread \(sessionID.prefix(8)): \(back) rows far below the screen kept from it") }
        }
        guard let top else { return }
        let gone = transcript.letGo(above: top, keeping: Self.keptAboveScreen, atLeast: Self.pageRows)
        if gone > 0 { note("thread \(sessionID.prefix(8)): \(gone) rows far above the screen let go of") }
    }

    /// The reader has come down to the last row the thread draws: the next page.
    public func showLater(_ sessionID: String) {
        transcripts[sessionID]?.showLater(Self.pageRows, atMost: Self.gatheredRows)
    }

    /// Straight to the thread's end.
    public func showEnd(_ sessionID: String) {
        guard let transcript = transcripts[sessionID] else { return }
        transcript.showEnd()
        transcript.flush()
    }
}

/// Words handed to an agent that its log, which is the transcript, hasn't
/// written yet (SessionRecord.unwritten).
struct UnwrittenTurn {
    var text: String
    /// How many of the log's user rows had these words when they were
    /// handed over, so the same words said again are told apart.
    var seen: Int
    /// The thread's last row then ("" for none): theirs comes after it.
    var after = ""
    var handed = ContinuousClock.now
    /// When the agent they were handed to went, if it has (`agentWent`).
    var orphaned: ContinuousClock.Instant?
}

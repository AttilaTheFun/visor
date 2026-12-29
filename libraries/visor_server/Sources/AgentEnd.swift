// What went with a session's agent when it ended: asked of its process as it
// ends, before the session's next one takes its place.

struct AgentEnd {
    /// Whether it was in the middle of a turn. Asked of its process: the
    /// session's own turn ends with the connection, and counts as begun by a
    /// message held for the next one.
    var cut = false
    /// Why, as its wrapper said.
    var why: String?
    /// Whether it had finished a turn before.
    var finishedATurn = false
    /// What it had running in the background, by label.
    var background: [String] = []

    init() {}

    @MainActor
    init(of record: SessionRecord) {
        let process = record.process as? HandingBackProcess
        cut = process?.heardWorking == true
        why = process?.cutOffWhy
        finishedATurn = process?.finishedATurn == true
        background = SessionRecord.backgroundProcesses(process?.backgroundAtItsEnd ?? record.info.background)
    }
}

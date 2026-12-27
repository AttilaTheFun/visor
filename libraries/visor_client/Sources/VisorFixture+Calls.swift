import VisorProtocol

// The `calls` screen: a thread as Codex leaves it after a long stretch of
// work, a prompt and then 1,500 tool calls with their results and not a
// word between, given a page of 100 rows at a time as a server gives it.
extension VisorFixture {
    static let callRows = 3000

    /// The page of rows before the one asked about; its last, before nil.
    static func calls(before: String?, session: String) -> Envelope {
        let end = before.flatMap { $0.split(separator: "-").last }.flatMap { Int($0) } ?? callRows + 1
        let start = max(0, end - 100)
        var page = Envelope(type: "earlier")
        page.session = session
        page.entries = (start..<end).map { callRow($0, session: session) }
        page.more = start > 0
        return page
    }

    private static func callRow(_ index: Int, session: String) -> TranscriptEntry {
        let id = "\(session)-call-\(index)"
        guard index > 0 else { return TranscriptEntry(id: id, role: .user, text: "Work through the whole list.") }
        guard index % 2 == 0 else {
            return TranscriptEntry(id: id, role: .assistant, text: "", activities: ["Ran sed -n '\(index),\(index + 40)p' Sources/File\(index).swift"])
        }
        let line = "\(index): a line of what the command printed, as long as most are\n"
        return TranscriptEntry(id: id, role: .tool, text: String(repeating: line, count: 30))
    }
}

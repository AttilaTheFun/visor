import VisorProtocol

extension TranscriptEntry {
    /// A tool call or its result and nothing to read: a run of them is one
    /// row in the thread (AgentUI's TranscriptBlock).
    var isToolCall: Bool {
        switch role {
        case .assistant: text.isEmpty && !activities.isEmpty
        case .tool: images.isEmpty
        case .user: false
        }
    }
}

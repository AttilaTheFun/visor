/// A download voice input offers before its first use: its id, its name and
/// what it costs ("574 MB, best for code").
public struct VisorDictationDownload: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let detail: String

    public init(id: String, title: String, detail: String) {
        self.id = id
        self.title = title
        self.detail = detail
    }
}

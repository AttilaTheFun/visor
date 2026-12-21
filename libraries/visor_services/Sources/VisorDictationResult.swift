/// What was heard: the text for the draft (cleaned where the device can),
/// and the words as heard.
public struct VisorDictationResult: Equatable, Sendable {
    public var text: String
    public var original: String

    public init(text: String, original: String) {
        self.text = text
        self.original = original
    }
}

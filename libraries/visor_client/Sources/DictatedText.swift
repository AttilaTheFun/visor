/// Words dictated for a session's draft from outside its composer (the Mac's
/// voice shortcut): its computer, the session, and the text.
public struct DictatedText: Equatable, Sendable {
    public let server: String
    public let session: String
    public let text: String

    public init(server: String, session: String, text: String) {
        self.server = server
        self.session = session
        self.text = text
    }
}

import ClaudeTranscript
import MessageCache
import Foundation
import VisorProtocol

/// The server's message cache: every session's rows, from the agents' own
/// files where they have one and from their events where they do not.
/// Tests point `shared` at a cache of their own.
@MainActor
public enum ServerCache {
    /// The cache given (the Mac app's, on the Visor volume; a test's), else
    /// the default, opened only when first read: a stored default would be
    /// opened by the first write too, making a file in Application Support
    /// the app never uses.
    public static var shared: MessageCache {
        get {
            if let given { return given }
            let opened = MessageCache.open(named: "messages")
            given = opened
            return opened
        }
        set { given = newValue }
    }
    private static var given: MessageCache?
}

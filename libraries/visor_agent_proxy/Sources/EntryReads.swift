// What a read-only entry's requests may be (docs/agent-proxy-host-rules.md):
// GET and HEAD, under the entry's paths, with no query unless it allows one.
// Whatever else is asked is answered by agent-proxy, nothing of it sent on.
//
// A path is judged as the server could read it: decoded, by whole segments.
// One that could be read two ways (`..`, a double slash, a backslash,
// an escape inside an escape) is refused, never tidied up and sent.

import Foundation

public struct EntryReads: Equatable, Sendable {
    /// The paths readable, each with what's under it ("/ac": /ac and
    /// /ac/…, never /account); none: every path.
    public var paths: [String]
    /// Whether a request may carry a query.
    public var query: Bool

    public init(paths: [String] = [], query: Bool = false) {
        self.paths = paths
        self.query = query
    }

    /// Names taken off a read: another method in a header, and a change to
    /// another protocol, would make it something else at the server.
    static let notReads: Set<String> = ["x-http-method-override", "x-http-method", "x-method-override", "upgrade", "http2-settings"]

    /// Why a request isn't sent on, and its status; nil when it is.
    func refusal(_ method: String, _ target: String) -> (status: Int, why: String)? {
        guard method == "GET" || method == "HEAD" else { return (405, "Only reads (GET and HEAD) go there: nothing was sent.") }
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard query || parts.count == 1 else { return (403, "A request there has no query: nothing was sent.") }
        guard let asked = Self.segments(String(parts[0])) else { return (403, "That path could be read two ways: nothing was sent.") }
        guard paths.isEmpty || paths.contains(where: { path in
            Self.segments(path).map { asked.starts(with: $0) } ?? false
        }) else { return (403, "That path isn't one agents may read there: nothing was sent.") }
        return nil
    }

    /// `path`'s segments, decoded; nil for one that could be read two ways.
    static func segments(_ path: String) -> [String]? {
        guard path.hasPrefix("/"), !path.contains("#"), let decoded = path.removingPercentEncoding, !decoded.contains("%"), !decoded.contains("\\"),
              !decoded.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return nil }
        // An escaped slash is a segment's end to some servers and a letter to others.
        guard decoded.filter({ $0 == "/" }).count == path.filter({ $0 == "/" }).count else { return nil }
        var segments = decoded.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // One slash at the end is the same place.
        if segments.last == "" { segments.removeLast() }
        // (`..;x` is `..` to a server that takes a segment's parameters off.)
        guard !segments.contains(where: { segment in
            segment.isEmpty || [".", ".."].contains(String(segment.prefix { $0 != ";" }))
        }) else { return nil }
        return segments
    }
}

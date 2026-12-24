// Visor's calls over HTTP, on an ephemeral session: no cache, cookies or
// credentials written to disk (URLSession.shared keeps them in
// ~/Library/Caches and ~/Library/HTTPStorages; Visor keeps nothing outside
// its volume and its container, docs/sandboxed.md).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension URLSession {
    /// One ephemeral session for this module's calls, each asked of the
    /// server afresh. An ephemeral session still caches in memory, and GitHub
    /// lets an answer be used again for a minute: a check before a write then
    /// read the state from before the last one (a cancelled run still
    /// pending, 24 Dec 2026).
    static let visorEphemeral: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()
}

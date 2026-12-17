// Visor's calls over HTTP, on an ephemeral session: no cache, cookies or
// credentials written to disk (URLSession.shared keeps them in
// ~/Library/Caches and ~/Library/HTTPStorages; Visor keeps nothing outside
// its volume and its container, docs/sandboxed.md).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension URLSession {
    /// One ephemeral session for this module's calls.
    static let visorEphemeral = URLSession(configuration: .ephemeral)
}

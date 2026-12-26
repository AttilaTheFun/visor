// Visor's calls over HTTP, on an ephemeral session: no cache, cookies or
// credentials written to disk (URLSession.shared keeps them in
// ~/Library/Caches and ~/Library/HTTPStorages; Visor keeps nothing outside
// its volume and its container, docs/sandboxed.md).

import Foundation

extension URLSession {
    /// One ephemeral session for this module's calls.
    static let visorEphemeral = URLSession(configuration: .ephemeral)
}

/// A call's delegate that follows no redirect: a credential it carries goes
/// to the host asked alone.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

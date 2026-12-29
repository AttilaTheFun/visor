// The registry over https (AgentPackageSource): each answer taken as it
// comes and stopped past its limit, no redirect followed, nothing of it kept
// but what's asked for.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization

public struct AgentPackageDownloads: AgentPackageSource {
    public init() {}

    public func read(_ url: URL, limit: Int) async throws -> Data {
        let taken = Mutex(Data())
        try await Taking.run(url, limit: Int64(limit)) { data in taken.withLock { $0.append(data) } }
        return taken.withLock { $0 }
    }

    public func download(_ url: URL, to destination: URL, limit: Int64) async throws {
        try Data().write(to: destination, options: .withoutOverwriting)
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        try await Taking.run(url, limit: limit) { try file.write(contentsOf: $0) }
    }
}

/// One request, its answer handed on piece by piece. A delegate that takes
/// the whole answer, as Linux's URLSession asks no other about a redirect.
private final class Taking: NSObject, URLSessionDataDelegate, Sendable {
    private struct Held {
        var taken: Int64 = 0
        var failure: (any Error)?
        var waiting: CheckedContinuation<Void, any Error>?
    }

    private let limit: Int64
    private let take: @Sendable (Data) throws -> Void
    private let held = Mutex(Held())

    private init(limit: Int64, take: @escaping @Sendable (Data) throws -> Void) {
        self.limit = limit
        self.take = take
    }

    static func run(_ url: URL, limit: Int64, take: @escaping @Sendable (Data) throws -> Void) async throws {
        let taking = Taking(limit: limit, take: take)
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 60
        settings.timeoutIntervalForResource = 3600
        // One piece at a time, in order.
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: settings, delegate: taking, delegateQueue: queue)
        // The session holds its delegate until it's told it's done with.
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting in
                taking.held.withLock { $0.waiting = waiting }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        fail(AgentPackageError.answered(response.statusCode), task)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 { fail(AgentPackageError.answered(status), dataTask) }
        if response.expectedContentLength > limit { fail(AgentPackageError.tooBig, dataTask) }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let fits = held.withLock { held in
            guard held.failure == nil else { return false }
            held.taken += Int64(data.count)
            return held.taken <= limit
        }
        guard fits else { return fail(AgentPackageError.tooBig, dataTask) }
        do { try take(data) } catch { fail(error, dataTask) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (waiting, failure) = held.withLock { held in
            defer { held.waiting = nil }
            return (held.waiting, held.failure ?? error)
        }
        if let failure { waiting?.resume(throwing: failure) } else { waiting?.resume() }
    }

    /// The first thing wrong is what's said.
    private func fail(_ error: any Error, _ task: URLSessionTask) {
        held.withLock { $0.failure = $0.failure ?? error }
        task.cancel()
    }
}

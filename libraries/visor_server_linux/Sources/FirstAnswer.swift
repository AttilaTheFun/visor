import Foundation
import FoundationNetworking
import Synchronization

/// One request's own answer, its redirects not followed: a 3xx is the
/// answer. Foundation's URLSession on Linux asks a delegate about a redirect
/// only where the delegate takes the whole answer; a task's own delegate, or
/// one beside a completion, is never asked, and the redirect is followed.
final class FirstAnswer: NSObject, URLSessionDataDelegate, Sendable {
    private struct Held {
        var body = Data()
        var response: URLResponse?
        var waiting: CheckedContinuation<(Data, URLResponse), any Error>?
    }

    private let held = Mutex(Held())

    static func to(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let answer = FirstAnswer()
        let session = URLSession(configuration: .ephemeral, delegate: answer, delegateQueue: nil)
        // The session holds its delegate until it's told it's done with.
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting in
                answer.held.withLock { $0.waiting = waiting }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        held.withLock { $0.response = response }
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        held.withLock { $0.body.append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (waiting, body, response) = held.withLock { held in
            defer { held.waiting = nil }
            return (held.waiting, held.body, held.response ?? task.response)
        }
        if let error { waiting?.resume(throwing: error) } else if let response { waiting?.resume(returning: (body, response)) } else {
            waiting?.resume(throwing: URLError(.badServerResponse))
        }
    }
}

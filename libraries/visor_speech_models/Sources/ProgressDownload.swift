// One file downloaded with URLSession, its progress told as it comes, to a
// file of its own in the temporary folder (moved there before URLSession
// deletes its own).

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Foundation

final class ProgressDownload: NSObject, URLSessionDownloadDelegate, Sendable {
    struct Refused: Error, CustomStringConvertible {
        let description: String
    }

    /// Where the download's end is awaited: set once, finished once.
    private actor Waiter {
        private var continuation: CheckedContinuation<URL, Error>?
        private var early: Result<URL, Error>?

        func wait(_ continuation: CheckedContinuation<URL, Error>) {
            if let early { return continuation.resume(with: early) }
            self.continuation = continuation
        }

        func finish(_ result: Result<URL, Error>) {
            guard let continuation else {
                if early == nil { early = result }
                return
            }
            self.continuation = nil
            continuation.resume(with: result)
        }
    }

    let url: URL
    let progress: @Sendable (Double) -> Void
    private let waiter = Waiter()

    init(url: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.url = url
        self.progress = progress
    }

    func run() async throws -> URL {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        let waiter = self.waiter
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Task {
                    await waiter.wait(continuation)
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        let waiter = self.waiter
        Task { await waiter.finish(result) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { return finish(.failure(Refused(description: "\(url.host ?? "") answered \(status)"))) }
        // Moved before this returns: URLSession deletes its own file then.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("speech-model-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            finish(.success(kept))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }
}

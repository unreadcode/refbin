import Foundation

/// Downloads one file with progress reports. Cancelling the calling task cancels the download.
public final class UpdateDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    /// Bytes received and bytes expected (-1 when the server does not say).
    public typealias Progress = @Sendable (_ received: Int64, _ expected: Int64) -> Void

    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, any Error>?
    private var destination: URL?
    private var result: Result<URL, any Error>?
    private var task: URLSessionDownloadTask?
    private var progress: Progress?

    override public init() {}

    /// Downloads `url` to `destination` (replacing a file already there) and returns it.
    public func download(_ url: URL, to destination: URL, progress: Progress? = nil) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, any Error>) in
                let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
                request.setValue("Refbin", forHTTPHeaderField: "User-Agent")
                let task = session.downloadTask(with: request)
                lock.withLock {
                    self.continuation = continuation
                    self.destination = destination
                    self.progress = progress
                    self.result = nil
                    self.task = task
                }
                if Task.isCancelled {
                    task.cancel()
                } else {
                    task.resume()
                }
                session.finishTasksAndInvalidate()
            }
        } onCancel: {
            lock.withLock { task }?.cancel()
        }
    }

    // MARK: URLSessionDownloadDelegate

    public func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        lock.withLock { progress }?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file is deleted when this method returns, so it is moved now.
        let outcome: Result<URL, any Error>
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            outcome = .failure(UpdateError.downloadFailed(status: http.statusCode))
        } else if let destination = lock.withLock({ destination }) {
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
                outcome = .success(destination)
            } catch {
                outcome = .failure(error)
            }
        } else {
            outcome = .failure(CancellationError())
        }
        lock.withLock { result = outcome }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, outcome): (CheckedContinuation<URL, any Error>?, Result<URL, any Error>?) = lock.withLock {
            defer {
                self.continuation = nil
                self.task = nil
                self.progress = nil
            }
            return (self.continuation, result)
        }
        if let error {
            let cancelled = (error as? URLError)?.code == .cancelled
            continuation?.resume(throwing: cancelled ? CancellationError() : error)
        } else if let outcome {
            continuation?.resume(with: outcome)
        } else {
            continuation?.resume(throwing: UpdateError.downloadFailed(status: 0))
        }
    }
}

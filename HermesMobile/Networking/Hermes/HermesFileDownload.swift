import Foundation

enum HermesFileDownload {
    static func file(session: URLSession, request: URLRequest, name: String,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> QuickLookTemporaryFile {
        let task = session.downloadTask(with: request)
        let receiver = Receiver(name: name, progress: progress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiver.begin(continuation)
                task.delegate = receiver
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    private final class Receiver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let name: String
        private let progress: @Sendable (Double) -> Void
        private let lock = NSLock()
        private var continuation: CheckedContinuation<QuickLookTemporaryFile, Error>?
        private var outcome: Result<QuickLookTemporaryFile, Error>?
        private var reportedPercent = -1

        init(name: String, progress: @escaping @Sendable (Double) -> Void) {
            self.name = name
            self.progress = progress
        }

        func begin(_ continuation: CheckedContinuation<QuickLookTemporaryFile, Error>) {
            lock.withLock { self.continuation = continuation }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0,
                  (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
            let fraction = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            let percent = Int(fraction * 100)
            let isNew = lock.withLock {
                guard percent != reportedPercent else { return false }
                reportedPercent = percent
                return true
            }
            if isNew { progress(fraction) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let outcome: Result<QuickLookTemporaryFile, Error>
            if let response = downloadTask.response as? HTTPURLResponse {
                if response.statusCode == 200 {
                    outcome = Result { try QuickLookTemporaryFile.adopting(location, name: name) }
                } else {
                    let body = [400, 403].contains(response.statusCode) ? Self.head(of: location) : nil
                    let detail = body.flatMap(BotArtifactDownload.refusalDetail)
                    outcome = .failure(BotArtifactDownload.refusal(status: response.statusCode, detail: detail))
                }
            } else {
                outcome = .failure(BotArtifactFailure.unavailable)
            }
            lock.withLock { self.outcome = outcome }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (continuation, outcome) = lock.withLock {
                defer { self.continuation = nil; self.outcome = nil }
                return (self.continuation, self.outcome)
            }
            if let error {
                continuation?.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error)
            } else {
                continuation?.resume(with: outcome ?? .failure(BotArtifactFailure.unavailable))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        private static func head(of file: URL) -> Data? {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            return try? handle.read(upToCount: 1024)
        }
    }
}

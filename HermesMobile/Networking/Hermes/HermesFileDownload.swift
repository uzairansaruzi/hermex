import Foundation

final class HermesTaskOutcome<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var result: Result<Value, Error>?

    func wait(for task: URLSessionTask) async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let settled: Result<Value, Error>? = lock.withLock {
                    if Task.isCancelled, result == nil { result = .failure(CancellationError()) }
                    if result == nil { self.continuation = continuation }
                    return result
                }
                if let settled {
                    task.cancel()
                    continuation.resume(with: settled)
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    func finish(_ outcome: Result<Value, Error>) {
        let waiting: CheckedContinuation<Value, Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = outcome
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: outcome)
    }

    func finish(completing error: Error?, otherwise outcome: Result<Value, Error>) {
        guard let error else { return finish(outcome) }
        finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
    }
}

final class HermesFileDownload: BotArtifactRedirectGuard, URLSessionDownloadDelegate, @unchecked Sendable {
    static func file(session: URLSession, request: URLRequest, name: String,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> QuickLookTemporaryFile {
        let task = session.downloadTask(with: request)
        let receiver = HermesFileDownload(name: name, progress: progress)
        task.delegate = receiver
        return try await receiver.outcome.wait(for: task)
    }

    private let outcome = HermesTaskOutcome<QuickLookTemporaryFile>()
    private let name: String
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var downloaded: Result<QuickLookTemporaryFile, Error>?
    private var reportedPercent = -1

    private init(name: String, progress: @escaping @Sendable (Double) -> Void) {
        self.name = name
        self.progress = progress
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
        let result = Result {
            guard let response = downloadTask.response as? HTTPURLResponse else { throw BotArtifactFailure.unavailable }
            guard response.statusCode == 200 else {
                let body = [400, 403].contains(response.statusCode) ? Self.head(of: location) : nil
                throw BotArtifactDownload.refusal(status: response.statusCode, body: body)
            }
            return try QuickLookTemporaryFile.adopting(location, name: name)
        }
        lock.withLock { downloaded = result }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result = lock.withLock {
            defer { downloaded = nil }
            return downloaded
        }
        outcome.finish(completing: error, otherwise: result ?? .failure(BotArtifactFailure.unavailable))
    }

    private static func head(of file: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: BotArtifactDownload.detailLimit)
    }
}

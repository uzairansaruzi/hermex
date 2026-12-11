import Foundation

struct BotArtifactBuffer {
    static let maximumBytes = 25 * 1024 * 1024
    let limit: Int
    private(set) var data = Data()

    init(limit: Int = maximumBytes) { self.limit = limit }

    mutating func append(_ chunk: Data) throws {
        guard chunk.count <= limit - data.count else { throw BotArtifactFailure.tooLarge }
        data.append(chunk)
    }
}

class BotArtifactRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    final func urlSession(_ session: URLSession, task: URLSessionTask,
                          willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                          completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum BotArtifactDownload {
    static func data(session: URLSession, request: URLRequest,
                     limit: Int? = BotArtifactBuffer.maximumBytes, allowsEmpty: Bool = false) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request, delegate: BotArtifactRedirectGuard())
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse else { throw BotArtifactFailure.unavailable }
        guard response.statusCode == 200 else {
            throw await refusal(status: response.statusCode, bytes: bytes)
        }
        if let limit, response.expectedContentLength > Int64(limit) { throw BotArtifactFailure.tooLarge }
        var buffer = BotArtifactBuffer(limit: limit ?? .max)
        var chunk = Data()
        chunk.reserveCapacity(64 * 1024)
        for try await byte in bytes {
            try Task.checkCancellation()
            chunk.append(byte)
            if chunk.count == 64 * 1024 {
                try buffer.append(chunk)
                chunk.removeAll(keepingCapacity: true)
            }
        }
        try Task.checkCancellation()
        try buffer.append(chunk)
        guard allowsEmpty || !buffer.data.isEmpty else { throw BotArtifactFailure.unavailable }
        return buffer.data
    }

    static let detailLimit = 1024

    static func refusal(status: Int, body: Data? = nil) -> Error {
        let detail = body.flatMap { (try? JSONDecoder().decode(BotJSON.self, from: $0))?["detail"].text }
        return switch status {
        case 401: BotFailure.rejected(401)
        case 403 where detail == nil: BotFailure.rejected(403)
        case 400 where detail == "Path points to a directory": BotArtifactFailure.folder
        default: BotArtifactFailure.unavailable
        }
    }

    static func refusal(status: Int, bytes: URLSession.AsyncBytes) async -> Error {
        guard status == 400 || status == 403 else { return refusal(status: status) }
        var body = Data()
        do {
            for try await byte in bytes {
                body.append(byte)
                if body.count == detailLimit { break }
            }
        } catch { return refusal(status: status) }
        return refusal(status: status, body: body)
    }
}

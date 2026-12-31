import Foundation
import os

final class WebuiProfileSwitches: Sendable {
    private let counts = OSAllocatedUnfairLock<[URL: (started: Int, finished: Int)]>(initialState: [:])

    func start(on server: URL) {
        counts.withLock { $0[server, default: (0, 0)].started += 1 }
    }

    func finish(on server: URL) {
        counts.withLock { $0[server, default: (0, 0)].finished += 1 }
    }

    func settledCount(on server: URL) -> Int? {
        counts.withLock {
            let count = $0[server, default: (0, 0)]
            return count.started == count.finished ? count.finished : nil
        }
    }
}

extension APIClient {
    static let profileSwitches = WebuiProfileSwitches()

    @MainActor var dictationTranscriber: ComposerTranscriber {
        var hasUploaded = false
        var switchesAtFirstUpload: Int?
        return { [baseURL] data, filename in
            let switches = Self.profileSwitches.settledCount(on: baseURL)
            if hasUploaded {
                guard let switches, switches == switchesAtFirstUpload else { throw BotFailure.stale }
            }
            hasUploaded = true
            switchesAtFirstUpload = switches
            let reply = try await self.transcribeAudio(data: data, filename: filename)
            guard reply.transcript?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else { return reply }
            return TranscribeResponse(ok: nil, transcript: reply.transcript, error: reply.error)
        }
    }

    func transcribeAudio(data: Data, filename: String) async throws -> TranscribeResponse {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        body.appendMultipart(fileField: "file", filename: filename, data: data, boundary: boundary)
        body.appendMultipartClosingBoundary(boundary)

        let (responseData, httpResponse) = try await sendMultipart(
            endpoint: .transcribe,
            body: body,
            contentType: "multipart/form-data; boundary=\(boundary)",
            requireSuccess: false
        )
        if let decoded = try? decode(TranscribeResponse.self, from: responseData) {
            return decoded
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw APIError.http(
                statusCode: httpResponse.statusCode,
                body: String(data: responseData, encoding: .utf8)
            )
        }
        return try decode(TranscribeResponse.self, from: responseData)
    }
}
